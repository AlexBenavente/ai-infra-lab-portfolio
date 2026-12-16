# These are the stack's contract. Consumers read them via terraform_remote_state,
# so renaming one is a breaking change for the eks and aws-gpu-node stacks.

output "vpc_id" {
  value = aws_vpc.lab.id
}

output "vpc_cidr" {
  value = aws_vpc.lab.cidr_block
}

output "public_subnet_ids" {
  description = "All public subnets, one per AZ. EKS needs at least two."
  value       = [for s in aws_subnet.public : s.id]
}

output "public_subnet_id_by_az" {
  description = "For single-AZ consumers like the GPU node, which pins an AZ for instance-type availability."
  value       = { for az, s in aws_subnet.public : az => s.id }
}

output "availability_zones" {
  value = [for az, s in aws_subnet.public : az]
}
