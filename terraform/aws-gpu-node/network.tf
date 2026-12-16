# The VPC, subnets, internet gateway and route tables moved to the persistent
# `terraform/network` stack on 2026-10-24. This node now consumes them.
#
# Before: this stack built its own VPC (10.20.0.0/16) and the EKS stack built
# another (10.30.0.0/16), so the two halves of the lab had no path between
# them and a destroy of either took its network with it.
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "ai-infra-lab-tfstate-<ACCOUNT_ID>-us-east-1-an"
    key    = "network/terraform.tfstate"
    region = "us-east-1"
  }
}

locals {
  vpc_id = data.terraform_remote_state.network.outputs.vpc_id

  # The GPU node pins an AZ because g4dn.xlarge is not offered in every one
  # (us-east-1e has none), so it selects a specific subnet rather than
  # taking the whole list the way EKS does.
  subnet_id = data.terraform_remote_state.network.outputs.public_subnet_id_by_az[var.availability_zone]
}
