# Persistent network stack. Applied once; NOT destroyed between sessions.
#
# Why this is its own stack rather than living inside the consumers:
#   - Blast radius. `terraform destroy` on the EKS stack must not be able to
#     delete the network. Previously it could, and would.
#   - Change cadence. Networks change rarely, clusters constantly.
#   - Multiple consumers. The GPU node and EKS both live here. Previously each
#     built its own VPC (10.20.0.0/16 and 10.30.0.0/16) with no path between
#     them, so the two halves of the lab could never interact.
#   - Ownership. At any real employer a network team owns CIDRs and peering,
#     and platform teams consume what they are given. This mirrors that.
#
# Everything here is free: VPC, subnets, internet gateway and route tables cost
# nothing. There is deliberately NO NAT gateway (~$32/mo, more than the whole
# lab budget), so this stack can stand permanently at $0.

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)
}

resource "aws_vpc" "lab" {
  cidr_block = var.vpc_cidr

  # Required for instances to get resolvable public DNS names, and by EKS.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.name}-vpc"
  }
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id

  tags = {
    Name = "${var.name}-igw"
  }
}

resource "aws_subnet" "public" {
  for_each = { for i, az in local.azs : az => i }

  vpc_id            = aws_vpc.lab.id
  availability_zone = each.key
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, each.value + 1)

  map_public_ip_on_launch = true

  tags = {
    Name = "${var.name}-public-${each.key}"

    # Tells the AWS Load Balancer Controller these subnets may host
    # internet-facing load balancers. Required the moment anything creates a
    # Service of type LoadBalancer; harmless until then.
    "kubernetes.io/role/elb" = "1"
  }
}

# This route is the only thing that makes the subnets above "public". There is
# no public/private flag on a subnet in AWS -- it is purely a consequence of
# whether the route table sends 0.0.0.0/0 to an internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }

  tags = {
    Name = "${var.name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}
