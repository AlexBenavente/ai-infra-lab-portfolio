# Traps — the catalog of things that have already bitten

The reference I open **when something breaks or before I touch the thing it describes**.

Every entry here was paid for once. ⛔ means it destroyed something; ⚠️ means it cost time.
Dates are when it happened. Where a runbook exists it is linked.

---

## 1. Wrong cluster — the single most time-wasting failure in this lab

⚠️ **Always confirm the kubectl context before diagnosing anything.** Up to three contexts have
existed: `kind-lab` (local Docker), `gpu-node` (k3s on EC2) and `eks-lab` (EKS). An unset
`KUBECONFIG` silently falls back to kind, which answers every command plausibly while having no
GPU, no RuntimeClasses and none of the lab's workloads.

- **2026-09-19: an hour lost** debugging a "broken" GPU stack that was perfectly healthy.
- **The signature to watch for: objects that should exist are simply absent.** That pattern is
  wrong-context far more often than real failure.
- `KUBECONFIG` set in an open shell overrides the merged config. `unset KUBECONFIG` if in doubt.
- Check with `make context` and look for the asterisk.

⚠️ **A context alias is a snapshot, not a binding.** It survives the cluster it describes.
Re-run `aws eks update-kubeconfig` after **every** cluster create, not just the first. A stale
endpoint gives DNS `NXDOMAIN`; a stale CA gives a TLS error. Both look like infrastructure faults
and neither is. `make eks-up` now does this automatically.

⚠️ **After a GPU node rebuild you need BOTH `make kubeconfig` and `make tunnel`.** The old
kubeconfig embeds the previous cluster's CA and client certs, so refreshing only the tunnel gives
a misleading `TLS handshake timeout`.

**Stale contexts were pruned on 2026-11-24.** If one reappears pointing at destroyed
infrastructure, delete it rather than working around it.

⚠️ **Pruning a context does NOT clear `current-context` — they are two steps.** After deleting the
selected context, the kubeconfig still names it, so every server-bound `kubectl` command aims at a
context that no longer exists while `kubectl config get-contexts` shows nothing selected. Found
2026-11-24 immediately after pruning. Always follow a delete with:
```bash
kubectl config use-context <the one you want>
kubectl config current-context
```

---

## 2. GPU stack on k3s

**The only correct order:**

1. NVIDIA driver on the host via `ubuntu-drivers install`.
2. `nvidia-container-toolkit` from **apt**, so the runtime lands in `/usr/bin` (on PATH).
3. Install k3s — it **auto-detects** the runtime, writes the containerd config itself, and creates
   an `nvidia` RuntimeClass.
4. GPU Operator with **both** `driver.enabled=false` **and** `toolkit.enabled=false`.

⛔ **NEVER enable the operator's toolkit component on k3s.** It replaces k3s's containerd template
with a 56-byte v2-schema stub, killing CNI and taking the whole node `NotReady` — not just the GPU.
**2026-09-18: cost a full node rebuild.** See `runbooks/gpu-node-bringup.md`.

⚠️ **`user_data.sh` installs the toolkit BEFORE k3s, and that order is load-bearing.** k3s only
auto-detects `nvidia-container-runtime` if it is on PATH at startup. Reordering the script
silently produces a node with a GPU that Kubernetes cannot schedule.

⚠️ **`nvidia` is a RuntimeClass, not the default runtime.** GPU pods need
`runtimeClassName: nvidia`. This will apply to KServe InferenceServices in Block D.

⚠️ **The public IP changes on every stop/start.** Never cache it; use `make ip`.

---

## 3. EKS

⚠️ **EKS caps pods per node by ENI capacity, not CPU or memory** — 17 on a t3.medium. There is no
equivalent on kind or k3s, so manifests that fit locally hit a wall here. **2026-10-27:** ArgoCD
timed out with a pod stuck Pending on "Too many pods".

⚠️ **Prefix delegation is TWO settings and either alone does nothing:**

- `ENABLE_PREFIX_DELEGATION` on the vpc-cni add-on, **and**
- `maxPods: 110` in a nodeadm NodeConfig (AL2023 is configured by nodeadm, not kubelet flags).

Both are in `terraform/eks`. Enabling only the CNI half leaves the ceiling at 17.

⚠️ **Changing an add-on's config does not recycle nodes.** max-pods is computed at node bootstrap.
`update-nodegroup-version --force` is a no-op when already on the latest AMI. Terminate the
instance and let the ASG replace it.

⚠️ **Node role minimization has a load-bearing order.** `AmazonEKS_CNI_Policy` was removed from the
node role because `aws-node` now holds those permissions through its own Pod Identity association
(`terraform/eks/cni-identity.tf`). **Add and verify the association BEFORE removing the policy,**
or nodes cannot join. Note a console-created cluster gets this association automatically and a
Terraform-built one does not.

⚠️ **The module leaves node disks unencrypted by default.** Found 2026-10-24 by comparing the
code-built cluster against the hand-built one. `encrypted`, `ami_type` and `metadata_options` are
all pinned explicitly now — an inherited default is not a decision.

⚠️ **`terraform/eks-bootstrap` is a separate stack on purpose.** Configuring `kubernetes`/`helm`
providers from a cluster created in the same apply gives unknown-value errors at plan time.

⚠️ **ESO's custom resources are a local Helm chart, not `kubernetes_manifest`.** That resource
validates against the cluster API at **plan** time, and these are CRs whose CRDs do not exist yet.
`depends_on` cannot fix a plan-time problem.

---

## 4. GitOps, ArgoCD and Kyverno

⚠️ **`selfHeal: true` means kubectl cannot hotfix anything.** ArgoCD restores from Git within
seconds. **Fix forward, always.**

⚠️ **Kyverno's webhook is fail-closed.** A CEL expression that *errors* denies the request exactly
as one that fails. Scope every rule with `operations: [CREATE, UPDATE]` — a DELETE review carries
no object spec. **2026-10-23: an unscoped rule made pods undeletable**, and `selfHeal` prevented
the obvious kubectl fix. Recovered by fixing forward in Git.

⚠️ **Image references must be fully qualified** under these policies. `nvidia/cuda:12.4` is
rejected; `docker.io/nvidia/cuda:12.4` passes. Phases 1.3/1.4 used the bare form — rewrite when
porting policies anywhere else.

⚠️ **`serviceMonitorSelectorNilUsesHelmValues: false`** (and the rule and podMonitor equivalents)
must stay set in the monitoring values. Otherwise Prometheus silently ignores any
ServiceMonitor or PrometheusRule that does not carry its own Helm release labels.

---

## 5. Terraform stacks

**Two are persistent, two are ephemeral. Know which before running destroy.**

| Stack | Lifecycle | Cost when idle |
|---|---|---|
| `terraform/network` | persistent, applied once | $0 |
| `terraform/guardrails` | persistent, applied once | $0 |
| `terraform/aws-gpu-node` | per session (`make up`/`down` = apply/destroy) | $0 |
| `terraform/eks` | **same session** (`make eks-up`/`eks-down`) | $0 |
| `terraform/eks-bootstrap` | **same session**, destroyed BEFORE eks | $0 |

- **The network stack is the contract.** Both compute stacks read `vpc_id` and subnet ids from its
  state via `terraform_remote_state`. Renaming one of its outputs breaks both.
- **`eks-bootstrap` must be destroyed before `eks`.** It reads the eks stack's state, so the
  reverse order leaves it unable to resolve its providers or clean up after itself.
- **The GPU node is destroyed, not stopped.** It was stopped until 2026-10-24, costing ~$8/month
  for an idle volume. `make up` is `terraform apply`, not `start-instances`.
- ⚠️ **A security group replacement can deadlock for 5+ minutes.** The fix is
  `create_before_destroy = true` **plus** `name_prefix` — both halves are required.
- ⚠️ **The Helm provider rejects version ranges.** Pin exact versions.
- ⚠️ **`terraform destroy` reporting success is not proof.** A partial destroy, a stale state file
  or a cluster created outside Terraform all look fine. `make eks-verify` is the check that matters.

---

## 6. Secrets and Pod Identity

⚠️ **Pod Identity injects credentials at admission only.** After creating or changing an
association, running pods never pick it up — `rollout restart` the workload. Check the **pod's**
env for `AWS_CONTAINER_CREDENTIALS_FULL_URI`, not the DaemonSet or Deployment template.

⚠️ **Reading an SSM SecureString needs BOTH `ssm:GetParameter` and `kms:Decrypt`.** Either alone
fails in a way that looks like the other.

⚠️ **Verify effects, not configuration.** Three silent no-ops were found this way. A related trap:
`aws ssm get-parameter --output text | wc -c` returns one byte too many because **the CLI appends
its own newline** — use `head -c -1` when checking a stored length.

**Reusable across clusters, do not delete:** IAM role `ai-infra-lab-pod-ssm-reader` and SSM
parameters `/ai-infra-lab/argocd/deploy-key` and `/ai-infra-lab/demo/api-key`. The role's trust
policy names only `pods.eks.amazonaws.com` — no cluster, no OIDC issuer — so it works against any
future cluster unchanged. That portability is the concrete advantage over IRSA.

---

## 7. AWS Deadline Cloud

⚠️ **Terraform cannot express Deadline Cloud.** Zero `aws_deadline_*` resources in AWS provider
6.65.0, confirmed from the installed provider schema. CLI or CloudFormation only. Same pattern as
EKS advanced control-plane config: new AWS services reach Terraform last.

⚠️ **Console defaults assume a service-managed fleet.** Two 2026-10-30 failures came from that:

- `jobRunAsUser` is never set. A service-managed fleet supplies its own job user; a
  customer-managed fleet must be told (currently `WORKER_AGENT_USER`).
- A **Conda queue environment** is added that shells out to tooling baked into AWS's worker AMI,
  failing with `exit 126` before Blender is ever reached. Delete it for a CMF.

⚠️ **Render with `-E CYCLES`, not EEVEE.** EEVEE is GPU-accelerated and needs an OpenGL/EGL
context; headless WSL has none and Blender segfaults (`EGL_BAD_MATCH`, then exit -11).

⚠️ **`botocore[crt]` is required in every virtualenv** when credentials come from `aws login` /
IAM Identity Center. Neither the worker agent nor the CLI pulls it in by default.

⚠️ **Separate virtualenvs are mandatory:** `~/deadline` (worker agent) and `~/deadline-cli`
(submission CLI). They pin conflicting versions of `deadline-job-attachments`.

⚠️ **Queue status `SCHEDULING` is the healthy state**, not "work is waiting". The warning sign is
`SCHEDULING_BLOCKED` (with a budget reason). Checked against the API reference 2026-12-03, after
expecting `IDLE` on an empty queue. Read `list-jobs` to know what is actually pending.

⚠️ **`kill -9` on the worker agent orphans the running render.** On 2026-12-03 Blender finished
its frame 17 s after the agent died, untracked, and the service requeued that frame anyway (it
rendered twice). The service took ~5 min to notice the dead worker. Render tasks must be
idempotent (a fixed output path per frame); check child processes right after any crash.
Detail: `drills/b2-deadline-worker-kill/README.md`.

**Billing shape:** per connected worker-hour at $0.015. Nothing bills while no worker is connected,
so the farm can stand permanently. **Stopping the agent (Ctrl-C) is the whole teardown.**

---

⚠️ **A Deadline Cloud monitor is welded to one IAM Identity Center instance** (2026-12-16).
Farm, queue and fleet members are users or groups in *that* instance's Identity Store. Turning the
account into an AWS Organization replaced the Identity Center instance, which orphaned the monitor
(`labmonitor` pointed at the deleted instance) and the farm's only member ("Group not found").
The farm, queue, fleet and jobs were untouched: they belong to the account. A monitor cannot be
re-pointed. Fix: compare `aws deadline get-monitor … identityCenterInstanceArn` with
`aws sso-admin list-instances`; create a group in the new Identity Store, delete and recreate the
monitor (same subdomain, same role) on the new instance, associate the group as farm `OWNER`,
disassociate the dead principal. CLI submission and the worker use CLI credentials, not the
monitor, so they are a separate check.

## 8. Verification habits that came out of all this

- **Verify effects, not configuration.** "The setting is applied" is not "the behavior changed".
- **Take two readings** to tell stuck from slow.
- **Prove a query can return data before alerting on it.** An empty result is ambiguous.
- **Find the root in the dependency shape**, not by chasing the leaf that errored.
- **Identify which layer an error comes from** — DNS, TLS, CNI and kubelet all sit below
  Kubernetes and produce errors that look like Kubernetes faults.
- **Check applied quota values, not the case status.** `CASE_CLOSED` only means resolved.
- **For "is it running", prefer the authoritative source over a local process grep.** On 2026-11-24
  a `pgrep -af deadline-worker-agent` reported a worker running when none was: the pattern matched
  the checking command's own command line. AWS's `list-fleets` showing 0 workers was the reliable
  reading. This is the same self-match the Makefile's `[s]sh` bracket trick exists to prevent — a
  `pkill -f 'ssh...'` recipe once killed `make` itself.
