# Runbook: GPU lab node bring-up (Terraform → driver → k3s → GPU Operator)

**Applies to:** the `ai-infra-lab` GPU node: EC2 `g4dn.xlarge` (Tesla T4), Ubuntu 22.04, single-node k3s
**Last verified:** 2026-09-18 by hand; automated on 2026-10-24 (AMI + `user_data`)
**Module:** `terraform/aws-gpu-node`

---

## What this covers

How I take the lab node from nothing to a single-node Kubernetes cluster that can schedule GPU
work, and the failures I hit getting there.

I built it by hand the first time, on 2026-09-18. Since 2026-10-24 the node boots from AWS's Deep
Learning Base AMI, which ships the NVIDIA driver, and `user_data.sh` installs the container
toolkit and k3s on first boot. The manual steps are still below: they're what the automation does,
and they're how I debug it when it fails.

---

## 1. Provision the node

```bash
make up            # terraform apply; the node provisions itself in ~3 min
```

That's `terraform apply` in `terraform/aws-gpu-node`. Read the plan before typing `yes`: it should
create exactly one `g4dn.xlarge`.

State is in S3 (versioned, SSE-S3, native locking via `use_lockfile`). `terraform.tfvars` holds
`allowed_cidr`, my public IP as a `/32`. It's gitignored, and a validation rule refuses
`0.0.0.0/0`.

If my ISP changes my IP, SSH stops working. Update `allowed_cidr` and re-apply:

```bash
curl -s https://checkip.amazonaws.com
```

Provisioning is done when this file exists, not when the instance shows `running`:

```bash
make ssh
cat /var/log/ai-infra-lab-provisioned     # driver, GPU name, k3s version, runtime checks
```

If it's missing, the log is `/var/log/cloud-init-output.log`. `user_data.sh` runs with
`set -e`, so it stops at the first step that failed.

## 2. The NVIDIA driver

The AMI ships it, so there's nothing to install. Check it:

```bash
nvidia-smi
```

Expected: `Tesla T4`, driver `595.91.07` (`nvidia-driver-595-open`), CUDA 13.2, 15360 MiB. Nothing
past this point works until it does.

On a plain Ubuntu AMI (how I did it the first time):

```bash
sudo apt-get update
sudo apt-get install -y ubuntu-drivers-common
sudo ubuntu-drivers devices          # shows the recommended driver
sudo ubuntu-drivers install
sudo reboot
```

### Symptom: "NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver"

Check in this order:

```bash
lspci | grep -i nvidia              # is the GPU on the bus at all?
lsmod | grep nvidia                 # is the kernel module loaded?
dmesg | grep -i nvidia | tail -20   # module load errors
dkms status                         # did the module build against this kernel?
```

- **No `lspci` entry:** wrong instance type, or the instance needs a stop/start, not a reboot.
- **In `lspci`, not in `lsmod`:** the module didn't load. Usually a kernel upgrade landed and the
  driver wasn't rebuilt for it. Re-run `sudo ubuntu-drivers install` and reboot.
- **`nouveau` in `lsmod`:** the open-source driver claimed the card. The NVIDIA packages normally
  blacklist it. If they didn't, blacklist `nouveau` and rebuild the initramfs.

## 3. The NVIDIA container toolkit, before k3s

Order matters here. At startup, k3s looks for `nvidia-container-runtime` on the system PATH. If
it finds it, k3s writes the containerd runtime config and an `nvidia` RuntimeClass by itself.
Install the toolkit first and the GPU is wired up for free. Install k3s first and you have to
restart k3s afterwards.

`user_data.sh` does this:

```bash
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg

curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list

sudo apt-get update
sudo apt-get install -y nvidia-container-toolkit
```

Then it checks, and so should you if you're doing this by hand:

```bash
which nvidia-container-runtime     # must be /usr/bin/nvidia-container-runtime
```

The path is the whole point. k3s searches `/usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin
/bin`. A toolkit installed anywhere else is invisible to it, and that's what bit me in step 5.

## 4. k3s

```bash
curl -sfL https://get.k3s.io | sh -
sudo k3s kubectl get nodes -o wide     # wait for Ready
```

This installed k3s v1.36.4+k3s1 with its own bundled containerd (`containerd://2.3.4-k3s1.36`),
and symlinks `kubectl`, `crictl` and `ctr` to the k3s binary. It doesn't touch any system Docker
or containerd.

Check that k3s picked up the GPU runtime:

```bash
sudo grep -B2 -A6 nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml
sudo k3s kubectl get runtimeclass
```

Expected: a `runtimes.'nvidia'` block with `BinaryName = "/usr/bin/nvidia-container-runtime"` and
`SystemdCgroup = true`, plus an `nvidia` RuntimeClass.

⚠️ `nvidia` is a RuntimeClass, not the default runtime. Every pod that needs the GPU has to set
`runtimeClassName: nvidia`. That includes KServe InferenceServices later, not just the operator.

k3s paths I keep coming back to:

| Thing | Path |
|---|---|
| kubeconfig | `/etc/rancher/k3s/k3s.yaml` |
| containerd socket | `/run/k3s/containerd/containerd.sock` |
| containerd generated config | `/var/lib/rancher/k3s/agent/etc/containerd/config.toml` |
| containerd config template | `/var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl` |
| service | `systemctl status k3s` |

The config uses containerd's v3 schema (`[plugins.'io.containerd.cri.v1.runtime']`), not v2. That
matters in step 5.

## 5. The GPU Operator, with its toolkit disabled

```bash
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia && helm repo update

helm install gpu-operator nvidia/gpu-operator \
  -n gpu-operator --create-namespace \
  --set driver.enabled=false \
  --set toolkit.enabled=false
```

- `driver.enabled=false`: the driver is already on the host.
- `toolkit.enabled=false`: k3s owns containerd. Don't let the operator manage it (see below).

`operator.runtimeClass` already defaults to `nvidia`, so it needs no override.

The acceptance test for the whole GPU stack:

```bash
kubectl describe node | grep -A7 Allocatable      # want nvidia.com/gpu: 1
kubectl get pods -n gpu-operator                  # validators Completed, daemonsets Running
```

Until `nvidia.com/gpu` shows up as allocatable, the OS can see the GPU but Kubernetes can't
schedule onto it.

### 🔴 Symptom: the whole node goes NotReady after installing the GPU Operator

This is what happened to me on 2026-09-18, when I installed the operator with its toolkit enabled.
It isn't a GPU failure. It takes the whole cluster down.

What I saw, in order:

```
Warning  FailedCreatePodSandBox  ... no runtime for "nvidia" is configured
Warning  NetworkNotReady         ... cni plugin not initialized     (repeating, hundreds of times)
Error    ... object "kube-system"/"kube-root-ca.crt" not registered
```

The `kube-system` pods broke too (coredns, traefik, metrics-server). That was the tell: the problem
was node-wide, not GPU-specific.

**Root cause.** The operator's `nvidia-container-toolkit-daemonset` writes its own containerd
config and restarts containerd. On k3s it doesn't merge. It replaces
`/var/lib/rancher/k3s/agent/etc/containerd/config.toml.tmpl` with a 56-byte stub:

```toml
imports = ["/etc/containerd/conf.d/*.toml"]
version = 2
```

That stub is a drop-in for standard containerd, which k3s doesn't use, and it's in the v2 schema
where k3s's containerd 2.3.4 expects v3. k3s regenerates `config.toml` from the template, so
containerd came back with no CNI and no runtimes. No pod could get a sandbox, and the node went
`NotReady`.

**Diagnosis:**

```bash
sudo wc -c /var/lib/rancher/k3s/agent/etc/containerd/config.toml   # 56 bytes = destroyed; healthy is KBs
sudo ls -la /var/lib/rancher/k3s/agent/etc/containerd/
```

**Fix: rebuild the node.** Repairing it in place is possible but slow and leaves residue. The
toolkit DaemonSet rewrites the stub on every containerd restart, and force-deleting the namespace
mid-recovery can wedge things further.

```bash
make down && make up
```

About 3 minutes for a fresh, provisioned node now; it was 2 for the instance plus 10 for the
manual install the first time. Then reinstall the operator with `toolkit.enabled=false`. The
prevention is simply never enabling the toolkit component on k3s.

### Symptom: `TLS handshake timeout` to 127.0.0.1:6443 after a rebuild

A rebuild invalidates both halves of cluster access, and both have to be refreshed:

```bash
make kubeconfig    # the old kubeconfig embeds the OLD cluster's CA and client certs
make tunnel        # the old tunnel points at the destroyed node's IP
```

If you refresh only the tunnel, you get a confusing TLS error instead of an obvious connection
failure, because a fresh k3s generates a whole new PKI.

## 6. Reach the cluster from the laptop

```bash
make kubeconfig     # merges k3s.yaml into ~/.kube/config as context 'gpu-node'
make tunnel         # ssh -L 6443:127.0.0.1:6443 -N -f
make context        # 'gpu-node' must have the asterisk
kubectl get nodes
```

The endpoint stays `127.0.0.1`; the tunnel carries it to the node.

### Symptom: `x509: certificate is valid for 10.x.x.x, 10.43.0.1, 127.0.0.1, ::1, not <public-ip>`

This isn't a network problem. A TLS handshake completed and a certificate came back, which proves
the security group rule and the API listener both work. Verification failed, not the connection.

k3s issues its API server certificate with SANs for the node's private IP, the cluster service IP
and loopback. The public IP isn't one of them, so `kubectl` rejects the cert when it dials that
address.

There are two fixes:

1. **Add the public IP as a SAN:** `tls-san:` entries in `/etc/rancher/k3s/config.yaml`, stop k3s,
   `sudo k3s certificate rotate`, start k3s.
2. **Tunnel to loopback:** leave the cert alone and reach the API at `127.0.0.1`, which it already
   covers.

I use (2). The node gets a new public IP every session, and I don't hold an Elastic IP because it
would bill between sessions, so (1) would mean rotating certs every time. The tunnel also keeps the
Kubernetes API off the internet entirely, which is why the security group has no 6443 ingress rule.

### Symptom: `kubectl` hangs mid-session, or after a security group change

The tunnel died. Bring it back:

```bash
make tunnel
```

## 7. Shut down

```bash
make down
```

Every session. `make down` is `terraform destroy`: the node costs **$0.526/hr** while it exists and
$0 once it's gone. Left running, it would be about $384/month, more than a year of my budget.

Until 2026-10-24 I stopped the node instead, and the 100 GB gp3 root volume kept billing about
$8/month while it sat there. Rebuilding from the AMI takes about 3 minutes, so destroying it costs
me nothing.

There's a safety net, but it's not a substitute: an EventBridge Scheduler rule force-stops the
instance at 23:00 America/New_York every day, and its IAM role can stop this one instance and
nothing else. A stopped node still bills for its volume until I run `make down`.

---

## Terraform gotchas from bring-up

**Security group descriptions are immutable** in the EC2 API. Changing one is `ForceNew`, so
Terraform replaces the whole security group. That's easy to miss when the change looks cosmetic.

**And that replacement deadlocks by default.** Terraform destroys before it creates, but AWS won't
delete a security group that's still attached to a network interface. The apply sat retrying
`DependencyViolation` for about 15 minutes and then failed. The fix takes both of these:

```hcl
resource "aws_security_group" "lab" {
  name_prefix = "ai-infra-lab-gpu-sg-"   # not `name`, see below
  # ...
  lifecycle {
    create_before_destroy = true
  }
}
```

`create_before_destroy` alone isn't enough. Building the replacement first collides with the
unique-name-per-VPC rule, so `name` has to become `name_prefix` and let AWS add a suffix. I'd do
this on any security group I expect to change.

---

## Prevention

| Risk | Control |
|---|---|
| Node left running | `make down` every session; EventBridge autostop at 23:00 ET as the backstop |
| Runaway spend | AWS Budgets at $40 (actual) and $80 (actual + forecast) |
| Driver broken after a kernel upgrade | Check `nvidia-smi` before assuming the cluster is healthy; re-run `ubuntu-drivers install` on a plain AMI |
| Lost Terraform state | S3 bucket versioning |

