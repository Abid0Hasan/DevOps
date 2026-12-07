output "github_deploy_role_arn" {
  description = "OIDC role ARN to set as the AWS_ROLE_ARN GitHub Actions variable."
  value       = aws_iam_role.github_deploy.arn
}

output "instance_id" {
  description = "EC2 instance ID for GitHub Actions SSM deployment configuration."
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IPv4 address for HTTP smoke testing."
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "Application base URL."
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}"
}

output "log_group_name" {
  description = "CloudWatch Logs group for container stdout/stderr."
  value       = aws_cloudwatch_log_group.app.name
}
