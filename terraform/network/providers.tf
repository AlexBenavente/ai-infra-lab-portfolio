provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = "ai-infra-lab"
      Stack   = "network"
      # Persistent, unlike the eks and aws-gpu-node stacks. Destroying this
      # breaks both of them.
      Lifecycle = "persistent"
    }
  }
}
