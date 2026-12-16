# The network is a separate, persistent stack. This cluster consumes it rather
# than building its own VPC, so `terraform destroy` here cannot delete the
# network -- which it could, and would, before 2026-10-24.
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = "ai-infra-lab-tfstate-<ACCOUNT_ID>-us-east-1-an"
    key    = "network/terraform.tfstate"
    region = "us-east-1"
  }
}

# ----------------------------------------------------------------------- eks ---
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  vpc_id     = data.terraform_remote_state.network.outputs.vpc_id
  subnet_ids = data.terraform_remote_state.network.outputs.public_subnet_ids

  # Public endpoint restricted to one address, private endpoint on so node
  # traffic reaches the API over VPC ENIs rather than hairpinning out through
  # the internet gateway.
  endpoint_public_access       = true
  endpoint_public_access_cidrs = [var.allowed_cidr]
  endpoint_private_access      = true

  # API, not API_AND_CONFIG_MAP. Access Entries only -- the legacy aws-auth
  # ConfigMap was editable into a cluster-wide lockout with no recovery path,
  # and was invisible to CloudTrail and IAM tooling.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  # Control plane logs are high volume (audit especially) and bill ~$0.50/GB
  # ingested. Off here; in production you would enable at least `audit` and
  # `authenticator` and accept the cost.
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni = {
      # Runs before nodes exist so pod networking is ready as they join.
      before_compute = true

      # Prefix delegation: the CNI assigns /28 IP prefixes to an ENI instead of
      # individual secondary IPs, raising the pods-per-node ceiling from 17 to
      # ~110 on a t3.medium at no extra cost.
      #
      # EKS caps pods per node by ENI capacity rather than CPU or memory, which
      # does not exist on kind or k3s -- the same manifests that fit locally hit
      # a wall here. On 2026-10-27 kube-system + ESO + a full ArgoCD exceeded 17
      # and left a pod permanently Pending with "Too many pods".
      #
      # ⚠️ Only affects nodes launched AFTER this is applied: the kubelet's
      # max-pods is computed at node bootstrap. Enabling it on a running cluster
      # requires recycling the node group.
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })

      # Scoped credentials for aws-node, so the node role need not carry
      # AmazonEKS_CNI_Policy. See cni-identity.tf for why.
      pod_identity_association = [{
        role_arn        = aws_iam_role.vpc_cni.arn
        service_account = "aws-node"
      }]
    }
    # The reason this cluster exists: workload identity without static keys.
    eks-pod-identity-agent = {}
    metrics-server         = {}
    # Free. Surfaces node faults as NodeConditions -- including
    # AcceleratedHardwareReady, i.e. GPU health -- and is the prerequisite for
    # node auto repair.
    eks-node-monitoring-agent = {}
  }

  eks_managed_node_groups = {
    default = {
      # Pinned rather than inherited. The module happened to default to AL2023
      # and to a hop limit of 1, but an inherited default is not a decision --
      # a future module version can change it and nothing will tell you.
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = [var.instance_type]

      # Node role minimization. AmazonEKS_CNI_Policy allows manipulating ENIs
      # and private IPs; on the node role, every pod scheduled there can reach
      # it through IMDS unless blocked. aws-node now holds those permissions
      # through its own Pod Identity association (see cni-identity.tf), so the
      # node role no longer needs them.
      #
      # ⚠️ The module warns this will stop nodes joining if the CNI has no other
      # credential source. That is why the association was added and verified
      # FIRST -- AWS_CONTAINER_CREDENTIALS_FULL_URI confirmed injected into the
      # aws-node pods -- before this was flipped. A node that joins after this
      # change is the proof that Pod Identity alone is sufficient.
      iam_role_attach_cni_policy = false

      # The module leaves node disks UNENCRYPTED by default. Found on
      # 2026-10-24 by comparing the built cluster against the hand-built one,
      # whose root volume was encrypted because we set it explicitly there.
      # Encryption at rest is a baseline control in every compliance regime,
      # and "encrypted or not depending on which module made it" is a bad
      # audit finding.
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 20
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      # Prefix delegation is TWO settings, and enabling it on the CNI alone
      # does nothing. The EKS AMI computes --max-pods at bootstrap from the
      # instance type's standard ENI formula -- (3 ENIs x 5 usable IPs) + 2 = 17
      # on a t3.medium -- so the kubelet keeps refusing to schedule past 17 even
      # though the CNI can now hand out /28 prefixes. Found on 2026-10-27 after
      # enabling the CNI half and watching the ceiling stay at 17.
      #
      # AL2023 nodes are configured by nodeadm, so this is a NodeConfig document
      # rather than a kubelet flag. 110 is Kubernetes' own recommended maximum
      # pods per node, and AWS advises capping there for instances under 30 vCPU
      # rather than using the full prefix-delegation arithmetic (which would
      # allow ~240 here and overwhelm a 2-vCPU node).
      cloudinit_pre_nodeadm = [{
        content_type = "application/node.eks.aws"
        content      = <<-EOT
          apiVersion: node.eks.aws/v1alpha1
          kind: NodeConfig
          spec:
            kubelet:
              config:
                maxPods: 110
        EOT
      }]

      # Asserted in code because we PROVED this matters: with a hop limit of 1
      # a container is one hop too far to reach 169.254.169.254, so a pod
      # cannot steal the node role's credentials. Verified by negative control
      # on 2026-10-23. A security property you test once but never declare
      # will regress quietly.
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }

      # min = max = 1. The ceiling matters more than the floor: nothing can
      # scale out and spend money unattended.
      min_size     = 1
      max_size     = 1
      desired_size = 1

      capacity_type = "ON_DEMAND"

      # Replaces nodes the monitoring agent marks unhealthy. With max_size 1
      # there is no headroom to surge, so replacement leaves a brief gap --
      # acceptable here, but in production set max_size above min_size so a
      # replacement can be added before the unhealthy node is drained.
      node_repair_config = {
        enabled = true
      }
    }
  }
}

# ------------------------------------------------------------- pod identity ---
# Reuses the role created by hand on 2026-10-23, against the cluster that was
# deleted the same day. Its trust policy names only pods.eks.amazonaws.com --
# no cluster, no OIDC issuer -- so it works here unchanged.
#
# Under IRSA the trust policy would reference the old cluster's OIDC issuer URL
# and this would not work at all. That portability is the concrete argument for
# Pod Identity, and this data source is the proof rather than the claim.
data "aws_iam_role" "ssm_reader" {
  name = "ai-infra-lab-pod-ssm-reader"
}

resource "aws_eks_pod_identity_association" "ssm_reader" {
  cluster_name    = module.eks.cluster_name
  namespace       = "demo"
  service_account = "ssm-reader"
  role_arn        = data.aws_iam_role.ssm_reader.arn
}
