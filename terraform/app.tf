# APP (IaaS): Application Load Balancer -> EC2 Auto Scaling group in the
# private subnets. Every instance configures itself at boot with Ansible.

locals {
  ansible_dir = abspath("${path.module}/../ansible")
  app_dir     = "${local.app_src}/app"

  # Content hashes (not zip hashes): unchanged files never cause a new upload or rollout.
  ansible_hash = substr(sha1(join("", [for f in sort(fileset(local.ansible_dir, "**")) : "${f}:${filesha1("${local.ansible_dir}/${f}")}"])), 0, 12)
  app_hash     = substr(sha1(join("", [for f in sort(fileset(local.app_dir, "**/*.py")) : "${f}:${filesha1("${local.app_dir}/${f}")}"])), 0, 12)
}

# ------------------------------------------------- packages in the releases bucket --

data "archive_file" "ansible" {
  type        = "zip"
  source_dir  = local.ansible_dir
  output_path = "${path.module}/build/ansible.zip"
}

resource "aws_s3_object" "ansible" {
  bucket = aws_s3_bucket.this["releases"].id
  key    = "ansible/ansible-${local.ansible_hash}.zip"
  source = data.archive_file.ansible.output_path
}

data "archive_file" "app" {
  type        = "zip"
  source_dir  = local.app_dir
  output_path = "${path.module}/build/app.zip"
}

resource "aws_s3_object" "app_initial" {
  bucket = aws_s3_bucket.this["releases"].id
  key    = "app/app-${local.app_release.version}-${local.app_hash}.zip"
  source = data.archive_file.app.output_path
}

# Pointer to the app version the servers must run. Terraform writes it once;
# afterwards Pipeline 2 owns it (so an infra change never rolls the app back).
resource "aws_s3_object" "current" {
  bucket       = aws_s3_bucket.this["releases"].id
  key          = "current.json"
  content_type = "application/json"
  content = jsonencode({
    app_version     = local.app_release.version
    app_package_key = aws_s3_object.app_initial.key
    commit          = "initial"
    deployed_by     = "terraform"
  })

  lifecycle {
    ignore_changes = [content]
  }
}

# ---------------------------------------------------------------- IAM role --

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "app" {
  name               = "${local.name}-app-ec2"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# Least privilege: read its own packages, read the file list, create download links.
data "aws_iam_policy_document" "app" {
  statement {
    sid     = "ReadReleases"
    actions = ["s3:GetObject"]
    resources = [
      "${aws_s3_bucket.this["releases"].arn}/ansible/*",
      "${aws_s3_bucket.this["releases"].arn}/app/*",
      "${aws_s3_bucket.this["releases"].arn}/current.json",
    ]
  }
  statement {
    sid       = "PresignDownloads"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.this["uploads"].arn}/files/*"]
  }
  statement {
    sid       = "ReadMetadata"
    actions   = ["dynamodb:Scan", "dynamodb:GetItem"]
    resources = [aws_dynamodb_table.files.arn]
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "app"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app.json
}

resource "aws_iam_instance_profile" "app" {
  name = "${local.name}-app-ec2"
  role = aws_iam_role.app.name
}

# ---------------------------------------------------------- launch template --

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_launch_template" "app" {
  name_prefix            = "${local.name}-app-"
  image_id               = data.aws_ssm_parameter.al2023.insecure_value
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.app.id]
  update_default_version = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  # IMDSv2 only
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 8
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(templatefile("${path.module}/templates/user_data.sh.tftpl", {
    region          = var.aws_region
    releases_bucket = aws_s3_bucket.this["releases"].bucket
    ansible_key     = aws_s3_object.ansible.key
    vars_json = jsonencode({
      aws_region     = var.aws_region
      table_name     = aws_dynamodb_table.files.name
      uploads_bucket = aws_s3_bucket.this["uploads"].bucket
      infra_version  = local.infra_version
      api_url        = "${aws_api_gateway_stage.v1.invoke_url}/files"
    })
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${local.name}-app" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags, { Name = "${local.name}-app" })
  }

  # A newer Amazon Linux image is not drift; instances pick it up at the next refresh.
  lifecycle {
    ignore_changes = [image_id]
  }
}

# ------------------------------------------------------- Auto Scaling group --

resource "aws_autoscaling_group" "app" {
  name                      = "${local.name}-app"
  vpc_zone_identifier       = aws_subnet.private[*].id
  min_size                  = var.asg_min
  max_size                  = var.asg_max
  desired_capacity          = var.asg_min
  health_check_type         = "ELB"
  health_check_grace_period = 300
  default_instance_warmup   = 180
  target_group_arns         = [aws_lb_target_group.app.arn]

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # Zero-downtime rollout whenever the launch template changes
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
      instance_warmup        = "180"
    }
  }

  tag {
    key                 = "Name"
    value               = "${local.name}-app"
    propagate_at_launch = true
  }

  # Autoscaling changes the desired count; that is not drift.
  lifecycle {
    ignore_changes = [desired_capacity]
  }

  depends_on = [
    aws_s3_object.current,
    aws_route_table_association.private,
    aws_vpc_endpoint.s3,
    aws_vpc_endpoint.dynamodb,
    aws_iam_role_policy.app,
  ]
}

resource "aws_autoscaling_policy" "cpu" {
  name                   = "${local.name}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 50
  }
}

# ------------------------------------------------------------ load balancer --

resource "random_password" "origin_secret" {
  length  = 40
  special = false
}

resource "aws_lb" "app" {
  name                       = "${local.name}-alb"
  load_balancer_type         = "application"
  internal                   = false
  security_groups            = [aws_security_group.alb.id]
  subnets                    = aws_subnet.public[*].id
  drop_invalid_header_fields = true

  access_logs {
    bucket  = aws_s3_bucket.this["logs"].id
    prefix  = "alb"
    enabled = true
  }

  depends_on = [aws_s3_bucket_policy.this]
}

resource "aws_lb_target_group" "app" {
  name                 = "${local.name}-app"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = aws_vpc.main.id
  target_type          = "instance"
  deregistration_delay = 30

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# Requests without CloudFront's secret header get 403: the load balancer
# cannot be used directly, only through CloudFront (HTTPS + WAF).
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }
}

resource "aws_lb_listener_rule" "from_cloudfront" {
  listener_arn = aws_lb_listener.http.arn
  priority     = 1

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }

  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [random_password.origin_secret.result]
    }
  }
}

# ------------------------------------------------------------------- WAF --

resource "aws_wafv2_web_acl" "alb" {
  count = var.enable_waf ? 1 : 0
  name  = "${local.name}-alb-waf"
  scope = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "aws-common"
    priority = 1
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-aws-common"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "aws-known-bad-inputs"
    priority = 2
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-aws-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  # Max 500 requests per 5 minutes per client IP (real IP from CloudFront's header)
  rule {
    name     = "rate-limit"
    priority = 3
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = 500
        aggregate_key_type = "FORWARDED_IP"
        forwarded_ip_config {
          header_name       = "X-Forwarded-For"
          fallback_behavior = "MATCH"
        }
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.name}-alb-waf"
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl_association" "alb" {
  count        = var.enable_waf ? 1 : 0
  resource_arn = aws_lb.app.arn
  web_acl_arn  = aws_wafv2_web_acl.alb[0].arn
}
