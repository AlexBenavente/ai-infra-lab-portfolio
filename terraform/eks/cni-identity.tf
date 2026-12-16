# Gives the VPC CNI its own scoped identity so the node role does not have to
# carry AmazonEKS_CNI_Policy.
#
# Why this matters beyond tidiness: every pod on a node can reach the node's
# IAM role unless IMDS is blocked, so permissions on the node role are
# effectively granted to every workload scheduled there. AmazonEKS_CNI_Policy
# allows manipulating ENIs and private IP addresses -- real network-level
# capability that only aws-node should have.
#
# This is AWS's own recommendation, and EKS applies it to its own add-on: a
# console-created cluster on 2026-10-23 had exactly this association created
# automatically. The Terraform-built cluster did NOT, which is a meaningful
# difference in defaults between the two paths and the reason removing the
# node-role policy would have broken the CNI outright.
#
# ORDER IS LOAD-BEARING. This role and association are added while the node
# role still has AmazonEKS_CNI_Policy. Only once the CNI is proven working
# through Pod Identity is the node-role attachment removed. Reversing that
# leaves the CNI with no credentials at all, and the module warns the result is
# nodes that cannot join the cluster.

resource "aws_iam_role" "vpc_cni" {
  name = "${var.name}-vpc-cni"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "vpc_cni" {
  role       = aws_iam_role.vpc_cni.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}
