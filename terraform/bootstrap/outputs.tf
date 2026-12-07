output "github_oidc_provider_arn" {
  value       = aws_iam_openid_connect_provider.github_actions.arn
  description = "Account-level GitHub Actions OIDC provider ARN shared across environments."
}

output "state_bucket_name" {
  value       = aws_s3_bucket.terraform_state.bucket
  description = "Use as the bucket value in terraform/backend.hcl."
}
