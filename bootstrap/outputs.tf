output "aws_account_id" {
  value = local.account_id
}

output "aws_region" {
  value = var.aws_region
}

output "state_bucket" {
  description = "Put this in terraform/backend.hcl of the main configuration."
  value       = aws_s3_bucket.state.bucket
}

output "github_repository_variables" {
  description = "Add these as Actions *variables* (not secrets) in GitHub. They are not sensitive."
  value = {
    infra_repo = {
      AWS_REGION         = var.aws_region
      AWS_ROLE_INFRA_ARN = aws_iam_role.infra.arn
      AWS_ROLE_DRIFT_ARN = aws_iam_role.drift.arn
      TF_STATE_BUCKET    = aws_s3_bucket.state.bucket
    }
    app_repo = {
      AWS_REGION       = var.aws_region
      AWS_ROLE_APP_ARN = aws_iam_role.app.arn
    }
  }
}
