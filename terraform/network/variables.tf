variable "region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  type    = string
  default = "ai-infra-lab"
}

variable "vpc_cidr" {
  description = "Single CIDR for the whole lab. Replaces the per-stack VPCs (10.20.0.0/16 for the GPU node, 10.30.0.0/16 for EKS) which could not reach each other."
  type        = string
  default     = "10.10.0.0/16"
}

variable "az_count" {
  description = "EKS requires subnets in at least two availability zones -- its control plane is multi-AZ and will not create with one."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2
    error_message = "EKS requires at least two availability zones."
  }
}
