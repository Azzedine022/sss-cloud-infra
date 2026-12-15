data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

resource "random_id" "suffix" {
  byte_length = 3
}

locals {
  name          = var.project
  account_id    = data.aws_caller_identity.current.account_id
  azs           = slice(data.aws_availability_zones.available.names, 0, var.az_count)
  infra_version = trimspace(file("${path.module}/../VERSION"))

  # The application repo, pinned as a git submodule (version link infra <-> app)
  app_src     = abspath("${path.module}/${var.app_src_path}")
  app_release = jsondecode(file("${local.app_src}/release.json"))

  tags = {
    Project      = var.project
    ManagedBy    = "terraform"
    InfraVersion = local.infra_version
    Repository   = "${var.github_owner}/sss-cloud-infra"
  }
}

# Version information read by Pipeline 2 (it has no access to the Terraform state).
resource "aws_ssm_parameter" "info" {
  for_each = {
    "infra/version"        = local.infra_version
    "app/asg-name"         = aws_autoscaling_group.app.name
    "app/lambda-name"      = aws_lambda_function.upload.function_name
    "app/releases-bucket"  = aws_s3_bucket.this["releases"].bucket
    "app/url"              = "https://${aws_cloudfront_distribution.app.domain_name}"
    "api/url"              = "${aws_api_gateway_stage.v1.invoke_url}/files"
    "alerts/sns-topic-arn" = aws_sns_topic.alerts.arn
  }

  name  = "/${var.project}/${each.key}"
  type  = "String"
  value = each.value
}
