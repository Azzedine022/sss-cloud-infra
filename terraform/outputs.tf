output "app_url" {
  description = "Open this in a browser: list and download files."
  value       = "https://${aws_cloudfront_distribution.app.domain_name}"
}

output "api_upload_url" {
  description = "POST files here (multipart form, header x-api-key)."
  value       = "${aws_api_gateway_stage.v1.invoke_url}/files"
}

output "api_key" {
  description = "Show with: terraform output -raw api_key"
  value       = aws_api_gateway_api_key.client.value
  sensitive   = true
}

output "upload_example" {
  description = "Example upload command (run `terraform output -raw api_key` for the key)."
  value       = "curl -H \"x-api-key: $(terraform output -raw api_key)\" -F \"file=@test.pdf\" -F \"description=My first upload\" ${aws_api_gateway_stage.v1.invoke_url}/files"
}

output "infra_version" {
  value = local.infra_version
}

output "app_version_initial" {
  value = local.app_release.version
}

output "uploads_bucket" {
  value = aws_s3_bucket.this["uploads"].bucket
}

output "releases_bucket" {
  value = aws_s3_bucket.this["releases"].bucket
}

output "asg_name" {
  value = aws_autoscaling_group.app.name
}

output "lambda_name" {
  value = aws_lambda_function.upload.function_name
}

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
