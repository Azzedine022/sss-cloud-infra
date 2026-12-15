# API (serverless): API Gateway REST API -> Lambda -> S3 + DynamoDB
#   POST /v1/files   upload (needs header x-api-key)
#   GET  /v1/health  health check

locals {
  # The web page (CloudFront) calls this API straight from the browser (upload button).
  # CORS tells the browser that exactly this one origin may do that.
  app_origin = "https://${aws_cloudfront_distribution.app.domain_name}"
}

data "archive_file" "api" {
  type        = "zip"
  source_dir  = "${local.app_src}/api"
  output_path = "${path.module}/build/api.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "api" {
  name               = "${local.name}-api-lambda"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# Least privilege: write its own logs, write uploaded files, write metadata. Nothing else.
data "aws_iam_policy_document" "api" {
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.api.arn}:*"]
  }
  statement {
    sid       = "StoreFiles"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.this["uploads"].arn}/files/*"]
  }
  statement {
    sid       = "StoreMetadata"
    actions   = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.files.arn]
  }
}

resource "aws_iam_role_policy" "api" {
  name   = "upload"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/${local.name}-upload"
  retention_in_days = 14
}

resource "aws_lambda_function" "upload" {
  function_name    = "${local.name}-upload"
  role             = aws_iam_role.api.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  timeout          = 15
  memory_size      = 256

  environment {
    variables = {
      BUCKET_NAME    = aws_s3_bucket.this["uploads"].bucket
      TABLE_NAME     = aws_dynamodb_table.files.name
      MAX_BYTES      = tostring(4 * 1024 * 1024)
      ALLOWED_ORIGIN = local.app_origin
    }
  }

  # After the first deploy the code belongs to Pipeline 2 (application repo).
  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }

  depends_on = [aws_cloudwatch_log_group.api, aws_iam_role_policy.api]
}

# ------------------------------------------------------------- API Gateway --

resource "aws_api_gateway_rest_api" "api" {
  name               = "${local.name}-api"
  description        = "File upload API"
  binary_media_types = ["multipart/form-data"]

  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

resource "aws_api_gateway_resource" "files" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "files"
}

resource "aws_api_gateway_method" "files_post" {
  rest_api_id      = aws_api_gateway_rest_api.api.id
  resource_id      = aws_api_gateway_resource.files.id
  http_method      = "POST"
  authorization    = "NONE"
  api_key_required = true
}

resource "aws_api_gateway_integration" "files_post" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.files.id
  http_method             = aws_api_gateway_method.files_post.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.upload.invoke_arn
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowApiGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.upload.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/POST/files"
}

# CORS preflight: the browser asks OPTIONS first (without API key, so no key is required here).
resource "aws_api_gateway_method" "files_options" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.files.id
  http_method   = "OPTIONS"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "files_options" {
  rest_api_id       = aws_api_gateway_rest_api.api.id
  resource_id       = aws_api_gateway_resource.files.id
  http_method       = aws_api_gateway_method.files_options.http_method
  type              = "MOCK"
  request_templates = { "application/json" = "{\"statusCode\": 200}" }
}

resource "aws_api_gateway_method_response" "files_options_200" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.files.id
  http_method = aws_api_gateway_method.files_options.http_method
  status_code = "200"
  response_parameters = {
    "method.response.header.Access-Control-Allow-Origin"  = true
    "method.response.header.Access-Control-Allow-Methods" = true
    "method.response.header.Access-Control-Allow-Headers" = true
  }
}

resource "aws_api_gateway_integration_response" "files_options_200" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.files.id
  http_method = aws_api_gateway_method.files_options.http_method
  status_code = aws_api_gateway_method_response.files_options_200.status_code
  response_parameters = {
    "method.response.header.Access-Control-Allow-Origin"  = "'${local.app_origin}'"
    "method.response.header.Access-Control-Allow-Methods" = "'POST,OPTIONS'"
    "method.response.header.Access-Control-Allow-Headers" = "'content-type,x-api-key'"
  }
  depends_on = [aws_api_gateway_integration.files_options]
}

# Errors produced by API Gateway itself (missing key = 403, throttled = 429) need the
# header too, otherwise the browser hides them and the page can only say "failed".
resource "aws_api_gateway_gateway_response" "cors" {
  for_each      = toset(["DEFAULT_4XX", "DEFAULT_5XX"])
  rest_api_id   = aws_api_gateway_rest_api.api.id
  response_type = each.value
  response_parameters = {
    "gatewayresponse.header.Access-Control-Allow-Origin" = "'${local.app_origin}'"
  }
}

# Health check answered by API Gateway itself (mock integration)
resource "aws_api_gateway_resource" "health" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "health"
}

resource "aws_api_gateway_method" "health_get" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.health.id
  http_method   = "GET"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "health_get" {
  rest_api_id       = aws_api_gateway_rest_api.api.id
  resource_id       = aws_api_gateway_resource.health.id
  http_method       = aws_api_gateway_method.health_get.http_method
  type              = "MOCK"
  request_templates = { "application/json" = "{\"statusCode\": 200}" }
}

resource "aws_api_gateway_method_response" "health_200" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.health.id
  http_method = aws_api_gateway_method.health_get.http_method
  status_code = "200"
}

resource "aws_api_gateway_integration_response" "health_200" {
  rest_api_id        = aws_api_gateway_rest_api.api.id
  resource_id        = aws_api_gateway_resource.health.id
  http_method        = aws_api_gateway_method.health_get.http_method
  status_code        = aws_api_gateway_method_response.health_200.status_code
  response_templates = { "application/json" = "{\"status\": \"ok\"}" }
  depends_on         = [aws_api_gateway_integration.health_get]
}

resource "aws_api_gateway_deployment" "api" {
  rest_api_id = aws_api_gateway_rest_api.api.id

  triggers = {
    # Only settings we write ourselves go into the hash. Hashing whole resources also pulls in values
    # the provider fills in during the apply, which changes the hash halfway through and makes
    # Terraform stop with "Provider produced inconsistent final plan".
    redeploy = sha1(jsonencode([
      aws_api_gateway_resource.files.path_part,
      aws_api_gateway_resource.health.path_part,
      aws_api_gateway_method.files_post.authorization,
      aws_api_gateway_method.files_post.api_key_required,
      aws_api_gateway_method.health_get.authorization,
      aws_api_gateway_method.files_options.authorization,
      aws_api_gateway_integration.files_post.type,
      aws_api_gateway_integration.health_get.type,
      aws_api_gateway_integration.files_options.type,
      aws_api_gateway_integration_response.files_options_200.response_parameters,
      local.app_origin,
      aws_api_gateway_rest_api.api.binary_media_types,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [
    aws_api_gateway_integration.files_post,
    aws_api_gateway_integration_response.health_200,
    aws_api_gateway_integration_response.files_options_200,
  ]
}

resource "aws_api_gateway_stage" "v1" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  deployment_id = aws_api_gateway_deployment.api.id
  stage_name    = "v1"
}

resource "aws_api_gateway_method_settings" "all" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  stage_name  = aws_api_gateway_stage.v1.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    throttling_burst_limit = 20
    throttling_rate_limit  = 10
  }
}

# API key + usage plan: only key holders can upload, with throttling and a daily quota.
resource "aws_api_gateway_api_key" "client" {
  name = "${local.name}-client"
}

resource "aws_api_gateway_usage_plan" "client" {
  name = "${local.name}-client"

  api_stages {
    api_id = aws_api_gateway_rest_api.api.id
    stage  = aws_api_gateway_stage.v1.stage_name
  }

  throttle_settings {
    burst_limit = 20
    rate_limit  = 10
  }

  quota_settings {
    limit  = 1000
    period = "DAY"
  }
}

resource "aws_api_gateway_usage_plan_key" "client" {
  key_id        = aws_api_gateway_api_key.client.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.client.id
}
