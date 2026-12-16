# AWS Deep Learning Base AMI: Ubuntu 22.04 with the open-source NVIDIA driver
# already installed and maintained by AWS. Resolved through SSM so it tracks the
# current release rather than going stale.
#
# This replaced a plain Canonical Ubuntu AMI on 2026-10-24. The original comment
# said "deliberately NOT the Deep Learning AMI -- installing the driver by hand
# is the Phase 1.2 exercise", which was right at the time. That exercise is done
# and written up in runbooks/gpu-node-bringup.md, including the GPU Operator /
# containerd failure it produced. Using the managed AMI now removes the slowest
# and most failure-prone step (driver install plus reboot, ~8 minutes) without
# losing the knowledge -- and it lets the node be destroyed between sessions
# instead of paying ~$8/mo for an idle 100 GB volume to preserve a hand-built
# machine.
data "aws_ssm_parameter" "gpu_ami" {
  name = var.ami_ssm_parameter
}

resource "aws_key_pair" "lab" {
  key_name   = var.key_name
  public_key = file(pathexpand(var.public_key_path))
}

resource "aws_security_group" "lab" {
  # name_prefix, not name: create_before_destroy below builds the replacement
  # while the old SG still exists, and SG names must be unique per VPC.
  name_prefix = "${var.name}-sg-"
  description = "SSH from operator IP only; k3s API reached via SSH tunnel"
  vpc_id      = local.vpc_id

  # A security group cannot be deleted while attached to an ENI. Terraform's
  # default destroy-then-create order therefore deadlocks on any change that
  # forces replacement (description and name are both immutable in the EC2 API).
  lifecycle {
    create_before_destroy = true
  }

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_cidr]
  }

  # No 6443 ingress: the k3s API is reached over an SSH tunnel (`make tunnel`),
  # so the Kubernetes API server is never exposed to the internet. This also
  # sidesteps the API cert SAN problem -- the cert covers 127.0.0.1, and the
  # node's public IP changes on every stop/start.

  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name}-sg"
  }
}

resource "aws_instance" "lab" {
  # nonsensitive() so the AMI id is legible in plan output; it is not a secret.
  ami                    = nonsensitive(data.aws_ssm_parameter.gpu_ami.value)
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  key_name               = aws_key_pair.lab.key_name
  vpc_security_group_ids = [aws_security_group.lab.id]

  # Self-provisioning on first boot. The driver ships in the AMI; this adds the
  # two remaining pieces, and ORDER IS LOAD-BEARING -- see user_data.sh.
  user_data                   = file("${path.module}/user_data.sh")
  user_data_replace_on_change = true

  # No Elastic IP: AWS bills EIPs even while the instance is stopped. The
  # auto-assigned IP is free when stopped and changes on each start, so
  # `make kubeconfig` rewrites the k3s endpoint each session.
  associate_public_ip_address = true

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    encrypted             = true
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = {
    Name = var.name
  }
}
