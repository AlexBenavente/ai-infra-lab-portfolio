variable "region" {
  description = "AWS region for the lab node."
  type        = string
  default     = "us-east-1"
}

variable "name" {
  description = "Name tag / prefix for the lab node and its security group."
  type        = string
  default     = "ai-infra-lab-gpu"
}

variable "ami_ssm_parameter" {
  description = "SSM parameter resolving to the node AMI. Defaults to AWS's Deep Learning Base AMI (Ubuntu 22.04, OSS NVIDIA driver preinstalled and AWS-maintained)."
  type        = string
  default     = "/aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-22.04/latest/ami-id"
}



variable "instance_type" {
  description = "GPU instance type. Cost constraint: do not exceed g4dn.xlarge without a deliberate reason."
  type        = string
  default     = "g4dn.xlarge"
}

variable "availability_zone" {
  description = "AZ to launch in. us-east-1e does not offer g4dn.xlarge."
  type        = string
  default     = "us-east-1a"

  validation {
    condition     = var.availability_zone != "us-east-1e"
    error_message = "us-east-1e has no g4dn.xlarge capacity. Use 1a, 1b, 1c, 1d, or 1f."
  }
}

variable "allowed_cidr" {
  description = "CIDR allowed to reach SSH (22). Your public IP as a /32. Re-apply when your ISP changes it."
  type        = string

  validation {
    condition     = var.allowed_cidr != "0.0.0.0/0"
    error_message = "Refusing to expose SSH and the k3s API to the whole internet. Use your own IP as a /32."
  }
}

variable "root_volume_size" {
  description = "Root EBS size in GB. Must be >= the AMI's own root volume (75 GB for the Deep Learning Base AMI) -- EBS can grow a volume from a snapshot but never shrink it."
  type        = number
  default     = 100

  validation {
    condition     = var.root_volume_size >= 75
    error_message = "Must be at least 75 GB: the Deep Learning Base AMI's root snapshot is 75 GB and EBS cannot shrink below it."
  }
}

variable "autostop_cron" {
  description = "When to force-stop the node. Safety net for a forgotten `make down`, not a substitute for it."
  type        = string
  default     = "cron(0 23 * * ? *)"
}

variable "autostop_timezone" {
  description = "IANA timezone for autostop_cron. EventBridge Scheduler handles DST; classic EventBridge rules are UTC-only."
  type        = string
  default     = "America/New_York"
}

variable "key_name" {
  description = "Name of the EC2 key pair created from public_key_path."
  type        = string
  default     = "lab-key"
}

variable "public_key_path" {
  description = "Public half of the SSH keypair. Only the public key is sent to AWS; the private key never enters Terraform state."
  type        = string
  default     = "~/.ssh/lab-key.pub"
}
