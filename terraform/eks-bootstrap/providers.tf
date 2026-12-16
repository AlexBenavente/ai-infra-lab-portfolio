# Cluster details come from the eks stack's state, NOT from resources created
# here. That is the whole reason this is a separate stack: provider config is
# evaluated before resources, so configuring a kubernetes/helm provider from a
# cluster created in the same apply produces unknown-value errors on a fresh
# run -- the classic Terraform/EKS chicken-and-egg that drives people to
# two-phase `-target` applies. Reading from remote state makes the values known.
data "terraform_remote_state" "eks" {
  backend = "s3"

  config = {
    bucket = "ai-infra-lab-tfstate-<ACCOUNT_ID>-us-east-1-an"
    key    = "eks/terraform.tfstate"
    region = "us-east-1"
  }
}

locals {
  cluster_name     = data.terraform_remote_state.eks.outputs.cluster_name
  cluster_endpoint = data.terraform_remote_state.eks.outputs.cluster_endpoint
  cluster_ca       = base64decode(data.terraform_remote_state.eks.outputs.cluster_certificate_authority_data)
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "ai-infra-lab"
      Stack     = "eks-bootstrap"
      Lifecycle = "ephemeral-destroy-same-session"
    }
  }
}

# exec auth rather than a static token: `aws eks get-token` is called at apply
# time and the credential is short-lived, so nothing long-lived is stored.
provider "kubernetes" {
  host                   = local.cluster_endpoint
  cluster_ca_certificate = local.cluster_ca

  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", local.cluster_name, "--region", var.region]
  }
}

provider "helm" {
  kubernetes = {
    host                   = local.cluster_endpoint
    cluster_ca_certificate = local.cluster_ca

    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", local.cluster_name, "--region", var.region]
    }
  }
}
