variable "region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  description = "Cluster name. Also prefixes the VPC and node group."
  type        = string
  default     = "lab-eks"
}

variable "kubernetes_version" {
  description = "ALWAYS the newest supported version. A version past its 14-month standard support window bills at $0.60/cluster-hour instead of $0.10 -- a 6x jump for doing nothing."
  type        = string
  default     = "1.37"
}

variable "allowed_cidr" {
  description = "CIDR allowed to reach the public API endpoint. Your IP as a /32. No default, so it cannot silently become 0.0.0.0/0."
  type        = string

  validation {
    condition     = var.allowed_cidr != "0.0.0.0/0"
    error_message = "Refusing to expose the Kubernetes API to the internet."
  }
}


variable "instance_type" {
  type    = string
  default = "t3.medium"
}
