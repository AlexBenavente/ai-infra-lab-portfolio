variable "region" {
  type    = string
  default = "us-east-1"
}

variable "repo_url" {
  description = "Git repo ArgoCD syncs from. SSH, because the deploy key is an SSH key."
  type        = string
  default     = "https://github.com/<GITHUB_USER>/ai-infra-lab-portfolio.git"
}

variable "deploy_key_parameter" {
  description = "SSM SecureString holding the ArgoCD deploy key. ESO reads this; the value never enters Terraform state."
  type        = string
  default     = "/ai-infra-lab/argocd/deploy-key"
}

variable "ssm_reader_role_name" {
  description = "Existing IAM role ESO assumes via Pod Identity. Already grants read on /ai-infra-lab/* -- reused unchanged across clusters and workloads."
  type        = string
  default     = "ai-infra-lab-pod-ssm-reader"
}
