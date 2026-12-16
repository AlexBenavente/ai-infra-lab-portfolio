variable "region" {
  description = "AWS region to watch. EKS clusters in other regions are not checked."
  type        = string
  default     = "us-east-1"
}

variable "notify_email" {
  description = "Address to alert. No default -- set it in terraform.tfvars, which is gitignored, so a personal email never lands in the repo."
  type        = string
}

variable "check_schedule" {
  description = "When to check for live EKS clusters. Evening, so a cluster created during a session is caught the same day rather than after a night of billing."
  type        = string
  default     = "cron(0 20 * * ? *)"
}

variable "check_timezone" {
  description = "IANA timezone for check_schedule. EventBridge Scheduler handles DST; classic EventBridge rules are UTC-only."
  type        = string
  default     = "America/New_York"
}
