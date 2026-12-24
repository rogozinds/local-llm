# ── Networking (Default VPC public subnet — avoids ~$32/mo NAT Gateway) ──────

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_subnet" "selected" {
  for_each = toset(data.aws_subnets.default.ids)
  id       = each.value
}

locals {
  # Pick the user-requested AZ if provided; otherwise pick the first default subnet.
  matching_subnets = var.availability_zone != "" ? [
    for s in values(data.aws_subnet.selected) : s
    if s.availability_zone == var.availability_zone
  ] : values(data.aws_subnet.selected)

  chosen_subnet = local.matching_subnets[0]
}

# ── AWS Deep Learning Base OSS Nvidia Driver GPU AMI ─────────────────────────

data "aws_ami" "dlami_gpu" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["Deep Learning Base OSS Nvidia Driver GPU AMI (Ubuntu ${var.ubuntu_version}) *"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# ── IAM Role for AWS Systems Manager (SSM Session Manager) ───────────────────

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "llm_host" {
  name_prefix        = "${var.project_name}-role-"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.llm_host.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "llm_host" {
  name_prefix = "${var.project_name}-profile-"
  role        = aws_iam_role.llm_host.name
}

# ── Security Group (0 inbound in SSM mode; port 22 only in SSH mode) ─────────

resource "aws_security_group" "llm_host" {
  name_prefix = "${var.project_name}-sg-"
  description = "Security group for Qwen4 llama-server GPU host"
  vpc_id      = data.aws_vpc.default.id

  dynamic "ingress" {
    for_each = var.access_mode == "ssh" && var.ssh_allowed_cidr != "" ? [1] : []
    content {
      description = "SSH access from operator CIDR"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [var.ssh_allowed_cidr]
    }
  }

  egress {
    description = "Outbound internet for Hugging Face, GHCR, apt, and SSM"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ── Persistent EBS Volume for GGUF Models (/data) ────────────────────────────
# Kept as a separate volume so you can change instance_type or upgrade the AMI
# without re-downloading ~32-36 GB of model weights.

resource "aws_ebs_volume" "models" {
  availability_zone = local.chosen_subnet.availability_zone
  size              = var.data_volume_size_gb
  type              = "gp3"
  iops              = 3000
  throughput        = 250
  encrypted         = true

  tags = {
    Name = "${var.project_name}-models-data"
  }
}

# ── EC2 GPU Instance ─────────────────────────────────────────────────────────

resource "aws_instance" "llm_host" {
  ami                         = data.aws_ami.dlami_gpu.id
  instance_type               = var.instance_type
  subnet_id                   = local.chosen_subnet.id
  availability_zone           = local.chosen_subnet.availability_zone
  associate_public_ip_address = true
  vpc_security_group_ids      = [aws_security_group.llm_host.id]
  iam_instance_profile        = aws_iam_instance_profile.llm_host.name
  key_name                    = var.access_mode == "ssh" && var.ssh_key_name != "" ? var.ssh_key_name : null

  # Enforce IMDSv2
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_size           = var.root_volume_size_gb
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  dynamic "instance_market_options" {
    for_each = var.use_spot ? [1] : []
    content {
      market_type = "spot"
      spot_options {
        instance_interruption_behavior = "stop"
        spot_instance_type             = "persistent"
      }
    }
  }

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    data_volume_id        = aws_ebs_volume.models.id
    llama_image           = var.llama_image
    model_hf_repo         = var.model_hf_repo
    model_alias           = var.model_alias
    context_size          = var.context_size
    parallel_slots        = var.parallel_slots
    idle_shutdown_minutes = var.idle_shutdown_minutes
  })

  user_data_replace_on_change = false

  tags = {
    Name = "${var.project_name}-gpu"
  }

  lifecycle {
    ignore_changes = [ami]
  }
}

resource "aws_volume_attachment" "models" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.models.id
  instance_id = aws_instance.llm_host.id
}
