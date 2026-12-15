# Alarms -> SNS -> email, and an audit trail of every API call in the account.

resource "aws_sns_topic" "alerts" {
  name = "${local.name}-alerts"
}

# Optional: only when alert_email is set. AWS then sends a confirmation email, click the link once.
# Without it the alarms still exist and show in the CloudWatch console.
resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  alarms = {
    alb-5xx = {
      description = "Load balancer returned 5xx errors"
      namespace   = "AWS/ApplicationELB"
      metric      = "HTTPCode_ELB_5XX_Count"
      statistic   = "Sum"
      period      = 300
      periods     = 1
      threshold   = 5
      dimensions  = { LoadBalancer = aws_lb.app.arn_suffix }
    }
    app-5xx = {
      description = "APP servers returned 5xx errors"
      namespace   = "AWS/ApplicationELB"
      metric      = "HTTPCode_Target_5XX_Count"
      statistic   = "Sum"
      period      = 300
      periods     = 1
      threshold   = 5
      dimensions  = { LoadBalancer = aws_lb.app.arn_suffix }
    }
    app-unhealthy = {
      description = "At least one APP server fails its health check"
      namespace   = "AWS/ApplicationELB"
      metric      = "UnHealthyHostCount"
      statistic   = "Maximum"
      period      = 60
      periods     = 5
      threshold   = 0
      dimensions  = { LoadBalancer = aws_lb.app.arn_suffix, TargetGroup = aws_lb_target_group.app.arn_suffix }
    }
    api-lambda-errors = {
      description = "Upload Lambda raised errors"
      namespace   = "AWS/Lambda"
      metric      = "Errors"
      statistic   = "Sum"
      period      = 300
      periods     = 1
      threshold   = 0
      dimensions  = { FunctionName = aws_lambda_function.upload.function_name }
    }
    api-5xx = {
      description = "API Gateway returned 5xx errors"
      namespace   = "AWS/ApiGateway"
      metric      = "5XXError"
      statistic   = "Sum"
      period      = 300
      periods     = 1
      threshold   = 0
      dimensions  = { ApiName = aws_api_gateway_rest_api.api.name, Stage = aws_api_gateway_stage.v1.stage_name }
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each            = local.alarms
  alarm_name          = "${local.name}-${each.key}"
  alarm_description   = each.value.description
  namespace           = each.value.namespace
  metric_name         = each.value.metric
  statistic           = each.value.statistic
  period              = each.value.period
  evaluation_periods  = each.value.periods
  threshold           = each.value.threshold
  comparison_operator = "GreaterThanThreshold"
  dimensions          = each.value.dimensions
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

# Records every AWS API call (who changed what) in the logs bucket.
resource "aws_cloudtrail" "main" {
  name                          = local.trail_name
  s3_bucket_name                = aws_s3_bucket.this["logs"].id
  s3_key_prefix                 = "cloudtrail"
  include_global_service_events = true
  is_multi_region_trail         = false # multi-region is not available on this account plan
  enable_log_file_validation    = true

  depends_on = [aws_s3_bucket_policy.this]
}
