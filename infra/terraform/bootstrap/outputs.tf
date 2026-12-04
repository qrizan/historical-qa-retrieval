output "state_bucket" {
  description = "S3 bucket for Terraform state; used in backend.hcl."
  value       = aws_s3_bucket.state.bucket
}

output "ecr_repository_url" {
  description = "Repository URL that CI pushes the application image to."
  value       = aws_ecr_repository.app.repository_url
}

output "github_actions_role_arn" {
  description = "Role that GitHub Actions on main assumes to push images."
  value       = aws_iam_role.github_ecr_push.arn
}
