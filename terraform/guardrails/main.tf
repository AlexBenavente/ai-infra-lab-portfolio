data "aws_caller_identity" "current" {}

# ----------------------------------------------------------------- alerting ---

resource "aws_sns_topic" "alerts" {
  name = "ai-infra-lab-guardrails"
}

# Email subscriptions require the recipient to click a confirmation link. Until
# that happens the subscription sits "pending" and silently delivers nothing --
# check for it after the first apply rather than assuming the alert works.
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.notify_email
}

# -------------------------------------------------------------------- lambda ---

data "archive_file" "check_eks" {
  type        = "zip"
  source_file = "${path.module}/lambda/check_eks.py"
  output_path = "${path.module}/.build/check_eks.zip"
}

resource "aws_iam_role" "check_eks" {
  name = "ai-infra-lab-guardrail-check-eks"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Deliberately minimal: list and describe clusters, publish to one topic, write
# its own logs. No eks:DeleteCluster -- this function must not be able to
# destroy anything even if its code is changed.
resource "aws_iam_role_policy" "check_eks" {
  name = "check-eks"
  role = aws_iam_role.check_eks.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["eks:ListClusters", "eks:DescribeCluster"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = "sns:Publish"
        Resource = aws_sns_topic.alerts.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${var.region}:${data.aws_caller_identity.current.account_id}:*"
      }
    ]
  })
}

resource "aws_lambda_function" "check_eks" {
  function_name = "ai-infra-lab-check-eks"
  role          = aws_iam_role.check_eks.arn

  filename         = data.archive_file.check_eks.output_path
  source_code_hash = data.archive_file.check_eks.output_base64sha256

  handler = "check_eks.lambda_handler"
  runtime = "python3.13"
  timeout = 30

  environment {
    variables = {
      WATCH_REGION = var.region
      TOPIC_ARN    = aws_sns_topic.alerts.arn
    }
  }
}

# Explicit, with a short retention. Without this AWS creates the group
# implicitly on first invocation with retention set to Never Expire, which
# quietly accumulates cost forever.
resource "aws_cloudwatch_log_group" "check_eks" {
  name              = "/aws/lambda/${aws_lambda_function.check_eks.function_name}"
  retention_in_days = 7
}

# ------------------------------------------------------------------ schedule ---

resource "aws_iam_role" "scheduler" {
  name = "ai-infra-lab-guardrail-scheduler"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      # Confused-deputy guard: only this account's scheduler may assume it.
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

resource "aws_iam_role_policy" "scheduler" {
  name = "invoke-check-eks"
  role = aws_iam_role.scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.check_eks.arn
    }]
  })
}

resource "aws_scheduler_schedule" "check_eks" {
  name        = "ai-infra-lab-check-eks"
  description = "Daily: alert if any EKS cluster is still running"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression          = var.check_schedule
  schedule_expression_timezone = var.check_timezone

  target {
    arn      = aws_lambda_function.check_eks.arn
    role_arn = aws_iam_role.scheduler.arn
  }
}
