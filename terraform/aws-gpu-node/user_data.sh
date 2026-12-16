#!/bin/bash
# First-boot provisioning for the GPU lab node.
#
# The NVIDIA driver already ships in the Deep Learning Base AMI, so this only
# adds the container toolkit and k3s -- neither of which needs a reboot, which
# is what makes the whole thing expressible as user_data.
#
# ORDER IS LOAD-BEARING. k3s detects nvidia-container-runtime at startup only
# if the binary is on the system PATH, and then writes the containerd runtime
# config and the `nvidia` RuntimeClass itself. Install k3s first and it sees
# nothing, leaving the GPU unusable by Kubernetes until you restart k3s.
#
# Do NOT "fix" that by enabling the GPU Operator's toolkit component: on k3s it
# replaces the containerd config template with a v2-schema stub, kills CNI, and
# takes the whole node NotReady. See runbooks/gpu-node-bringup.md.
#
# Output lands in /var/log/cloud-init-output.log.

set -euxo pipefail

export DEBIAN_FRONTEND=noninteractive

# ---------------------------------------------------------------- toolkit ---
# From apt, so nvidia-container-runtime lands in /usr/bin -- on the PATH k3s
# searches. The GPU Operator's copy goes to /usr/local/nvidia/toolkit/, which
# k3s cannot see; that single path difference caused a node rebuild on
# 2026-09-18.
install -d -m 0755 /usr/share/keyrings

curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg

curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  > /etc/apt/sources.list.d/nvidia-container-toolkit.list

apt-get update -qq
apt-get install -y nvidia-container-toolkit

# Gate: if the runtime is not on PATH, k3s will not detect it, and continuing
# produces a cluster that looks healthy but cannot schedule GPU work.
command -v nvidia-container-runtime

# -------------------------------------------------------------------- k3s ---
curl -sfL https://get.k3s.io | sh -

k3s kubectl wait --for=condition=Ready node --all --timeout=180s

# ------------------------------------------------------------ verification ---
# Written so `make status` or a human can confirm provisioning actually
# finished, rather than inferring it from the instance being "running".
{
  echo "provisioned: $(date -Is)"
  echo "driver: $(nvidia-smi --query-gpu=driver_version --format=csv,noheader || echo UNAVAILABLE)"
  echo "gpu: $(nvidia-smi --query-gpu=name --format=csv,noheader || echo UNAVAILABLE)"
  echo "k3s: $(k3s --version | head -1)"
  echo "nvidia runtime in containerd: $(grep -c nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml || echo 0)"
  echo "runtimeclasses: $(k3s kubectl get runtimeclass -o name | wc -l)"
} > /var/log/ai-infra-lab-provisioned

cat /var/log/ai-infra-lab-provisioned
