data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  state_bucket = "${var.project}-tfstate-${local.account_id}-${var.aws_region}"
  infra_repo   = "${var.github_owner}/${var.infra_repo}"
  app_repo     = "${var.github_owner}/${var.app_repo}"
}

# ---------------------------------------------------------------------------
# 1. Remote state bucket for the main Terraform configuration
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket

  # Protects the state of the whole environment against `terraform destroy`
  # of this bootstrap. Set to false only when you close the project for good.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

# Refuse any request that is not over TLS.
data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket     = aws_s3_bucket.state.id
  policy     = data.aws_iam_policy_document.state_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.state]
}

# ---------------------------------------------------------------------------
# 2. GitHub Actions OIDC: pipelines log in to AWS without stored keys
# ---------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# GitHub puts a "subject" in every token. Repositories created after 15 July 2026 use an
# immutable subject with numeric IDs (repo:owner@OWNER_ID/repo@REPO_ID), older ones use the
# plain names (repo:owner/repo). Both prefixes are trusted: the plain one for older repos and
# the immutable one when you set the *_subject_prefix variables (Settings > Actions > OIDC).
locals {
  infra_prefixes = compact(["repo:${local.infra_repo}", var.infra_repo_subject_prefix])
  app_prefixes   = compact(["repo:${local.app_repo}", var.app_repo_subject_prefix])
}

# Builds a trust policy that only accepts tokens from the given GitHub subjects.
data "aws_iam_policy_document" "trust" {
  for_each = {
    # Pipeline 1: validate/plan on main, apply only from the protected environment
    infra = flatten([for p in local.infra_prefixes : ["${p}:ref:refs/heads/main", "${p}:environment:production"]])
    # Pipeline 2: application deploys from main of the app repo
    app = flatten([for p in local.app_prefixes : ["${p}:ref:refs/heads/main", "${p}:environment:production"]])
    # Pipeline 3: scheduled and manual runs on main of the infra repo
    drift = [for p in local.infra_prefixes : "${p}:ref:refs/heads/main"]
  }

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value
    }
  }
}

# --- Role used by Pipeline 1 (infrastructure apply) -------------------------
# Needs to create IAM roles, VPCs, load balancers, ... so it gets admin rights.
# Mitigation: only the main branch / protected environment can assume it.
resource "aws_iam_role" "infra" {
  name                 = "${var.project}-gha-infra"
  assume_role_policy   = data.aws_iam_policy_document.trust["infra"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "infra_admin" {
  role       = aws_iam_role.infra.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AdministratorAccess"
}

# --- Role used by Pipeline 2 (application deploy) ---------------------------
# Least privilege: can only touch the application parts, never the infra.
data "aws_iam_policy_document" "app_deploy" {
  statement {
    sid       = "ReleasesBucketList"
    actions   = ["s3:ListBucket"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::${var.project}-releases-*"]
  }
  statement {
    sid       = "ReleasesBucketObjects"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["arn:${data.aws_partition.current.partition}:s3:::${var.project}-releases-*/*"]
  }
  statement {
    sid = "UpdateLambdaCode"
    actions = [
      "lambda:UpdateFunctionCode",
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
      "lambda:PublishVersion",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:lambda:${var.aws_region}:${local.account_id}:function:${var.project}-*"]
  }
  statement {
    sid       = "RollAppInstances"
    actions   = ["autoscaling:StartInstanceRefresh"]
    resources = ["arn:${data.aws_partition.current.partition}:autoscaling:${var.aws_region}:${local.account_id}:autoScalingGroup:*:autoScalingGroupName/${var.project}-*"]
  }
  statement {
    sid = "ReadOnlyDescribe"
    actions = [
      "autoscaling:DescribeAutoScalingGroups",
      "autoscaling:DescribeInstanceRefreshes",
    ]
    resources = ["*"]
  }
  statement {
    sid = "ReadVersionParameters"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:ssm:${var.aws_region}:${local.account_id}:parameter/${var.project}/*"]
  }
}

resource "aws_iam_role" "app" {
  name                 = "${var.project}-gha-app"
  assume_role_policy   = data.aws_iam_policy_document.trust["app"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "app" {
  name   = "app-deploy"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app_deploy.json
}

# --- Role used by Pipeline 3 (drift + security report) ----------------------
# Read-only everywhere, plus permission to send the report.
resource "aws_iam_role" "drift" {
  name                 = "${var.project}-gha-drift"
  assume_role_policy   = data.aws_iam_policy_document.trust["drift"].json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "drift_readonly" {
  role       = aws_iam_role.drift.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy_attachment" "drift_securityaudit" {
  role       = aws_iam_role.drift.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/SecurityAudit"
}

data "aws_iam_policy_document" "drift_report" {
  statement {
    sid       = "PublishReport"
    actions   = ["sns:Publish"]
    resources = ["arn:${data.aws_partition.current.partition}:sns:${var.aws_region}:${local.account_id}:${var.project}-*"]
  }
}

resource "aws_iam_role_policy" "drift_report" {
  name   = "drift-report"
  role   = aws_iam_role.drift.id
  policy = data.aws_iam_policy_document.drift_report.json
}

# ---------------------------------------------------------------------------
# 3. Cost guard: email before the free credit is gone
# ---------------------------------------------------------------------------

resource "aws_budgets_budget" "monthly" {
  name         = "${var.project}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Count real usage, ignoring the credit, so alerts fire before the credit runs out.
  cost_types {
    include_credit = false
    include_refund = false
  }

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}
