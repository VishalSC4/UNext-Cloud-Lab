data "archive_file" "cleanup_lambda" {
  type        = "zip"
  output_path = "${path.module}/templates/cleanup_lambda_pkg.zip"
  source {
    content = templatefile("${path.module}/templates/cleanup_lambda.py.tftpl", {
      project_name = var.project_name
      aws_region   = var.aws_region
    })
    filename = "cleanup_lambda.py"
  }
}

resource "aws_cloudwatch_log_group" "cleanup" {
  name              = "/aws/lambda/${local.cleanup_lambda_name}"
  retention_in_days = 7
  tags              = merge(local.common_tags, { Name = "${local.cleanup_lambda_name}-logs" })
}

resource "aws_lambda_function" "cleanup" {
  function_name    = local.cleanup_lambda_name
  role             = aws_iam_role.cleanup_lambda.arn
  handler          = "cleanup_lambda.lambda_handler"
  runtime          = "python3.12"
  timeout          = 300
  memory_size      = 256
  filename         = data.archive_file.cleanup_lambda.output_path
  source_code_hash = data.archive_file.cleanup_lambda.output_base64sha256

  environment {
    variables = {
      PROJECT_NAME = var.project_name
      LAB_REGION   = var.aws_region
    }
  }

  tags = merge(local.common_tags, { Name = local.cleanup_lambda_name })

  depends_on = [
    aws_iam_role_policy.cleanup_lambda,
    aws_iam_role_policy_attachment.cleanup_basic,
    aws_cloudwatch_log_group.cleanup,
  ]
}

resource "aws_cloudwatch_event_rule" "cleanup" {
  name                = local.cleanup_rule_name
  description         = "Trigger TTL cleanup every 15 minutes"
  schedule_expression = "rate(15 minutes)"
  tags                = merge(local.common_tags, { Name = local.cleanup_rule_name })
}

resource "aws_cloudwatch_event_target" "cleanup" {
  rule      = aws_cloudwatch_event_rule.cleanup.name
  target_id = "CleanupLambda"
  arn       = aws_lambda_function.cleanup.arn
}

resource "aws_lambda_permission" "cleanup_eventbridge" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.cleanup.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.cleanup.arn
}
