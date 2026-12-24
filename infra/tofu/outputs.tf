output "instance_id" {
  description = "EC2 instance ID of the Qwen4 GPU host."
  value       = aws_instance.llm_host.id
}

output "aws_region" {
  description = "AWS region where the instance is deployed."
  value       = var.aws_region
}

output "aws_profile" {
  description = "AWS CLI profile used to deploy the instance."
  value       = var.aws_profile
}

output "availability_zone" {
  description = "Availability zone of the GPU instance and persistent model volume."
  value       = aws_instance.llm_host.availability_zone
}

output "public_ip" {
  description = "Current public IPv4 (changes across stop/start; not required when using SSM)."
  value       = aws_instance.llm_host.public_ip
}

output "data_volume_id" {
  description = "Persistent EBS volume ID mounted at /data for model weights."
  value       = aws_ebs_volume.models.id
}

locals {
  profile_flag = var.aws_profile != "" ? " --profile ${var.aws_profile}" : ""
}

output "ssm_tunnel_command" {
  description = "Command to forward local 127.0.0.1:6969 to the remote llama-server via AWS SSM."
  value       = "aws ssm start-session${local.profile_flag} --region ${var.aws_region} --target ${aws_instance.llm_host.id} --document-name AWS-StartPortForwardingSession --parameters '{\"portNumber\":[\"8080\"],\"localPortNumber\":[\"6969\"]}'"
}

output "ssh_tunnel_command" {
  description = "Command to forward local 127.0.0.1:6969 via SSH (only when access_mode = 'ssh')."
  value       = var.access_mode == "ssh" ? "ssh -N -L 6969:127.0.0.1:8080 ubuntu@${aws_instance.llm_host.public_ip}" : "SSH disabled (access_mode = 'ssm')"
}

output "start_command" {
  description = "Start the stopped GPU instance."
  value       = "aws ec2 start-instances${local.profile_flag} --region ${var.aws_region} --instance-ids ${aws_instance.llm_host.id}"
}

output "stop_command" {
  description = "Stop the GPU instance ($0/hr compute while stopped)."
  value       = "aws ec2 stop-instances${local.profile_flag} --region ${var.aws_region} --instance-ids ${aws_instance.llm_host.id}"
}
