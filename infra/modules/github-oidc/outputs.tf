output "role_arn" {
  description = "Put this in the AWS_ROLE_ARN GitHub secret"
  value       = aws_iam_role.gha.arn
}

output "oidc_provider_arn" {
  value = aws_iam_openid_connect_provider.github.arn
}
