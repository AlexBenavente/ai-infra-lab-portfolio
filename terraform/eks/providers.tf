provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = "ai-infra-lab"
      Stack   = "eks"
      # Flags this stack as intentionally short-lived, for anyone (including
      # future me) auditing the account and wondering if it was forgotten.
      Lifecycle = "ephemeral-destroy-same-session"
    }
  }
}
