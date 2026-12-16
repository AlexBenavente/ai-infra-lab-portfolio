output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "kubeconfig_command" {
  description = "Note the --alias: three clusters exist and wrong-context has already cost an hour once."
  value       = "aws eks update-kubeconfig --name ${module.eks.cluster_name} --region ${var.region} --alias eks-lab"
}

# Consumed by terraform/eks-bootstrap via terraform_remote_state. These are
# this stack's contract -- renaming one breaks the bootstrap stack.
output "cluster_certificate_authority_data" {
  value = module.eks.cluster_certificate_authority_data
}

output "cluster_region" {
  value = var.region
}
