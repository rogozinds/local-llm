variable "aws_region" {
  description = "AWS region to deploy into (e.g. us-east-1, eu-central-1)."
  type        = string
  default     = "us-east-1"
}

variable "aws_profile" {
  description = "Optional AWS CLI / SSO profile name. Leave empty to use environment credentials."
  type        = string
  default     = ""
}

variable "project_name" {
  description = "Name prefix for AWS resources."
  type        = string
  default     = "qwen4-local-llm"
}

variable "instance_type" {
  description = "EC2 GPU instance type. Recommended: g6.2xlarge (L4 24GB, 32GB RAM), g5.2xlarge (A10G 24GB), or g6e.xlarge (L40S 48GB)."
  type        = string
  default     = "g6.2xlarge"
}

variable "use_spot" {
  description = "Request a Spot instance (~50% cheaper, but can be interrupted by AWS). Keep false for reliable start/stop persistence."
  type        = bool
  default     = false
}

variable "ubuntu_version" {
  description = "Ubuntu version for the AWS Deep Learning Base OSS Nvidia Driver GPU AMI."
  type        = string
  default     = "24.04"
}

variable "availability_zone" {
  description = "Optional AZ override (must match an AZ in the default VPC that supports the chosen GPU instance type). Leave empty to auto-select."
  type        = string
  default     = ""
}

variable "root_volume_size_gb" {
  description = "Root EBS gp3 volume size in GiB (OS, Docker images, CUDA; DLAMI requires >= 75 GiB)."
  type        = number
  default     = 80
}

variable "data_volume_size_gb" {
  description = "Persistent EBS gp3 volume size in GiB mounted at /data for GGUF model cache."
  type        = number
  default     = 100
}

variable "access_mode" {
  description = "Remote access method: 'ssm' (recommended, zero inbound ports via AWS Session Manager) or 'ssh' (port 22 restricted to ssh_allowed_cidr)."
  type        = string
  default     = "ssm"

  validation {
    condition     = contains(["ssm", "ssh"], var.access_mode)
    error_message = "access_mode must be either 'ssm' or 'ssh'."
  }
}

variable "ssh_key_name" {
  description = "Existing EC2 key pair name. Required only when access_mode = 'ssh'."
  type        = string
  default     = ""
}

variable "ssh_allowed_cidr" {
  description = "CIDR block allowed to connect over SSH (e.g. '203.0.113.10/32'). Required only when access_mode = 'ssh'."
  type        = string
  default     = ""
}

variable "llama_image" {
  description = "Docker image for llama-server with CUDA support."
  type        = string
  default     = "ghcr.io/ggml-org/llama.cpp:server-cuda"
}

variable "model_hf_repo" {
  description = "Hugging Face repo:quant passed to llama-server -hf."
  type        = string
  default     = "unsloth/Qwen4-35B-A3B-GGUF:UD-IQ4_XS"
}

variable "model_alias" {
  description = "Short model ID exposed via /v1/models (used by Pi and OpenAI-compatible clients)."
  type        = string
  default     = "qwen4-35b"
}

variable "context_size" {
  description = "Context window (-c) for llama-server."
  type        = number
  default     = 131072
}

variable "parallel_slots" {
  description = "Number of concurrent inference slots (-np) for llama-server."
  type        = number
  default     = 1
}

variable "idle_shutdown_minutes" {
  description = "Auto-stop the EC2 instance after this many minutes of inactivity (0 disables auto-shutdown)."
  type        = number
  default     = 45
}

variable "extra_tags" {
  description = "Additional tags applied to all AWS resources."
  type        = map(string)
  default     = {}
}
