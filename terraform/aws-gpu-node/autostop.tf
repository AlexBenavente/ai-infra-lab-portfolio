# Cost safety net: force-stops the node nightly in case `make down` is forgotten.
# One forgotten weekend at $0.526/hr costs more than a month of everything else.
#
# Uses an EventBridge Scheduler universal target to call ec2:StopInstances
# directly — no Lambda to write, deploy, or pay for.

data "aws_caller_identity" "current" {}

resource "aws_iam_role" "autostop" {
  name = "${var.name}-autostop"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      # Guards against the confused-deputy problem: only this account's
      # scheduler may assume the role.
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = data.aws_caller_identity.current.account_id
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "autostop" {
  name = "${var.name}-autostop"
  role = aws_iam_role.autostop.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "ec2:StopInstances"
      Resource = "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/${aws_instance.lab.id}"
    }]
  })
}

resource "aws_scheduler_schedule" "autostop" {
  name        = "${var.name}-autostop"
  description = "Nightly force-stop of the ai-infra-lab GPU node"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression          = var.autostop_cron
  schedule_expression_timezone = var.autostop_timezone

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.autostop.arn

    input = jsonencode({
      InstanceIds = [aws_instance.lab.id]
    })
  }
}
