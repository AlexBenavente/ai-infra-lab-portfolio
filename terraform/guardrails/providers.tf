provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = "ai-infra-lab"
      Stack   = "guardrails"
    }
  }
}
