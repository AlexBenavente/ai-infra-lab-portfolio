output "sns_topic_arn" {
  description = "Alert topic. Confirm the email subscription before trusting this guardrail."
  value       = aws_sns_topic.alerts.arn
}

output "lambda_name" {
  description = "Invoke manually to test: aws lambda invoke --function-name <this> /dev/stdout"
  value       = aws_lambda_function.check_eks.function_name
}
