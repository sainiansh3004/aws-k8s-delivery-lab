output "aws_region" {
  description = "Region the lab runs in."
  value       = var.aws_region
}

output "instance_id" {
  description = "k3s node instance ID (SSM target)."
  value       = aws_instance.node.id
}

output "public_ip" {
  description = "Public IPv4 of the k3s node (used by Ansible)."
  value       = aws_instance.node.public_ip
}

output "public_dns" {
  description = "Public DNS name of the k3s node."
  value       = aws_instance.node.public_dns
}

output "app_url" {
  description = "URL served by the Traefik ingress on port 80."
  value       = "http://${aws_instance.node.public_dns}"
}

output "ecr_repository_url" {
  description = "ECR repository the pipeline pushes to."
  value       = aws_ecr_repository.api.repository_url
}

output "ci_role_arn" {
  description = "Role GitHub Actions (cd.yml) assumes through OIDC."
  value       = aws_iam_role.github_deploy.arn
}

output "drift_role_arn" {
  description = "Read-only role GitHub Actions (drift.yml) assumes through OIDC."
  value       = aws_iam_role.github_drift.arn
}

output "alerts_topic_arn" {
  description = "SNS topic CloudWatch alarms publish to."
  value       = aws_sns_topic.alerts.arn
}

output "ssm_session_command" {
  description = "Open a shell on the node without SSH."
  value       = "aws ssm start-session --region ${var.aws_region} --target ${aws_instance.node.id}"
}
