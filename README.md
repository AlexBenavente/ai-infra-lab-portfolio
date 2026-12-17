# AWS infrastructure for rendering and GPU workloads

I’m a Senior Cloud Engineer with a background in animation, VFX and render farm support. In this ongoing personal lab, I use AWS and Kubernetes to explore what happens between an artist publishing a shot and a render farm delivering the final frames.

## Start here

| Studio problem | What I found in the lab |
| --- | --- |
| [What happens when a worker dies mid-render?](drills/b2-deadline-worker-kill/README.md) | During a 40-frame Blender job, AWS Deadline Cloud requeued the stranded tasks after about **5 minutes 12 seconds**. A Blender process kept running and finished a frame. That made predictable output paths important for retries. |
| [Can an old revision reach the final queue?](pipeline/README.md) | The Python submission tool checks approval for the exact version and file hash. The worker checks the hash again before starting Blender. |
| [How do I spot an idle GPU that’s still allocated?](docs/gpu-observability.md) | I used NVIDIA DCGM, Prometheus and Grafana on a Tesla T4. I triggered **two alerts** by holding a GPU idle and temporarily lowering the temperature threshold. |
| [Did EKS prefix delegation actually take effect?](docs/traps.md) | I checked the node’s configured pod limit after enabling prefix delegation. It went from **17 to 110**. I measured the setting only. |

The [pipeline walkthrough](pipeline/README.md) includes 20 test cases you can run locally. The [GPU inference exercise](docs/frame-inference.md) is a proposed experiment. GPU validation is pending.

## At a glance

| What | Why it matters | Where |
|---|---|---|
| **GPU node on Kubernetes** (Tesla T4 on EC2, k3s, NVIDIA GPU Operator) | GPU scheduling end to end, verified from inside a container, not just "the chart installed" | [`terraform/aws-gpu-node`](terraform/aws-gpu-node), [runbook](runbooks/gpu-node-bringup.md) |
| **GPU observability** (DCGM exporter, Prometheus, Grafana) with two alerts **proven by making them fire** | An alert that has never fired is a hypothesis. One of them is a *cost* alert: a GPU held but idle | [write-up](docs/gpu-observability.md), [`gitops/manifests/monitoring`](gitops/manifests/monitoring) |
| **GitOps + policy as code** (ArgoCD app-of-apps, three enforcing Kyverno policies) on kind and on EKS | Including a real outage I caused with my own policy, and how I recovered through Git | [`gitops/`](gitops) |
| **EKS in Terraform** with Pod Identity, External Secrets and a minimized node role | Secrets that never touch Terraform state; one IAM role reused across three clusters unchanged | [`terraform/eks`](terraform/eks), [`terraform/eks-bootstrap`](terraform/eks-bootstrap) |
| **AWS Deadline Cloud render farm** with a customer-managed fleet (the worker runs on my own PC) | Cloud scheduling, local compute: a hybrid setup for this lab | [drill](drills/b2-deadline-worker-kill/README.md), [`pipeline/jobs`](pipeline/jobs) |
| **A small pipeline library in Python** (`labpipe`): publish → review → approval-gated final render | A shot goes through a note, a revision and an approval, and the final render is refused unless its file hash matches the approved one. 20 test cases | [`pipeline/`](pipeline) |
| **Cost guardrails**: whole lab well under $30/month | Ephemeral compute, a nightly auto-stop, and a daily alarm if an EKS cluster is left running | [`terraform/guardrails`](terraform/guardrails), [`autostop.tf`](terraform/aws-gpu-node/autostop.tf), [`Makefile`](Makefile) |

## Architecture

```mermaid
flowchart LR
  subgraph PC["My PC (Windows + WSL2)"]
    TF["Terraform · kubectl · make"]
    KIND["kind cluster<br/>(free GitOps test bed)"]
    WORKER["Deadline worker + Blender<br/>(customer-managed fleet)"]
    PIPE["labpipe<br/>publish · review · submit"]
  end

  GH[("GitHub<br/>(source of truth)")]

  subgraph AWS["AWS us-east-1"]
    subgraph PERSIST["Persistent (pennies a month)"]
      NET["VPC + public subnets"]
      GUARD["Guardrails:<br/>daily 'EKS exists' alarm,<br/>AWS Budgets (console)"]
      STATE[("S3 Terraform state<br/>(native locking)")]
      SSM[("SSM Parameter Store<br/>(secrets)")]
    end
    subgraph EPH["Ephemeral (created and destroyed each session)"]
      GPU["g4dn.xlarge · Tesla T4<br/>k3s + GPU Operator<br/>DCGM → Prometheus → Grafana<br/>nightly auto-stop"]
      EKS["EKS<br/>ArgoCD · Kyverno<br/>External Secrets · Pod Identity"]
    end
    DL["Deadline Cloud<br/>farm + queue"]
  end

  TF --> PERSIST
  TF --> EPH
  GH -- "ArgoCD pulls" --> KIND
  GH -- "ArgoCD pulls" --> EKS
  SSM -- "Pod Identity + ESO" --> EKS
  PIPE -- "submit job" --> DL
  DL -- "schedules work" --> WORKER
  TF -. "SSH tunnel only<br/>(k3s API not exposed)" .-> GPU
```

**Why it's shaped like this:**
- **Persistent vs ephemeral stacks.** The network, state and guardrails live in their own
  Terraform stacks and are never destroyed. Compute is created and destroyed in the same session,
  so a forgotten cluster can't quietly cost a month's budget. EKS can't be stopped, only deleted.
- **Public subnets with tight security groups**, not private subnets: a NAT gateway (~$32/month)
  would cost more than the whole lab. In production I would use private subnets, and the reason it
  differs here is written down.
- **The k3s API is never exposed to the internet.** kubectl reaches it over an SSH tunnel to
  `127.0.0.1`, which also avoids rotating its certificate every time the node's IP changes.

## Things that broke, and what I did

I kept the failure reports alongside the fixes so I can check the same assumptions when I rebuild.

- **I took out pod deletion with my own policy.** A Kyverno rule matched DELETE requests, which
  carry no object spec, so its CEL expression errored. Kyverno's webhook is fail-closed, so an
  error means a deny, and pods became undeletable. `kubectl edit` was no escape hatch either:
  ArgoCD's self-heal restored the broken policy from Git within seconds. I fixed it forward in Git.
  *Lesson: fail-closed webhooks turn policy bugs into outages.* → [`gitops/policies`](gitops/policies)
- **The GPU Operator took down the whole node, not just the GPU.** Helm reported success, then the
  node went NotReady. I traced it below Kubernetes to a 56-byte containerd config: the operator's
  toolkit component had overwritten k3s's config with a stub. I rebuilt from Terraform instead of repairing by hand
  (a clean node in ~2 minutes, driver and k3s ~10 more), then fixed the install order so a future failure stays inside one
  namespace. → [runbook](runbooks/gpu-node-bringup.md)
- **An hour debugging the wrong cluster.** An empty `KUBECONFIG` silently fell back to my local
  kind cluster, which answered every question plausibly. I fixed the tooling rather than promising
  to be careful: one named context, and `make context` before anything else. → [traps §1](docs/traps.md)
- **Killing a render worker mid-job, on purpose.** I wrote down my predictions first, then sent
  `kill -9` to the worker during a 40-frame job. Deadline Cloud took **~5 min 12 s** to notice and
  requeued the stranded tasks itself. The orphaned Blender process finished a frame nobody was
  tracking, and that was harmless only because every task writes a fixed path.
  *Lesson: render tasks must be idempotent.* → [drill write-up](drills/b2-deadline-worker-kill/README.md)
- **Three settings that silently did nothing** while porting to EKS: a Helm value the chart didn't
  have, half of prefix delegation, and a check that read the CLI's output instead of the stored
  value. All three were caught by checking the effect, not the config. Prefix delegation, once
  complete, raised the configured pod limit from **17 to 110** on the same instance type. → [traps §3, §8](docs/traps.md)

The full catalog of every trap, by layer, with the date each one cost me something:
[`docs/traps.md`](docs/traps.md).

## The pipeline slice: one shot, two takes

`pipeline/` is a deliberately small library that walks one shot through the loop an artist lives in:

1. **Publish** a work file as an immutable version with a sha256 in a JSON sidecar. Versions come
   from publishing, never from saving, and a published file can't be overwritten.
2. **Preview**: a Deadline Cloud job renders it and encodes a review movie. A clean run took 3 min 42 s
   from submit to finished movie.
3. **Review**: frame-anchored notes and an approval, recorded against the exact hash that was
   reviewed.
4. **Final**: the final render is refused unless the version is approved *and* its bytes are
   unchanged since approval.

Standard library only, 20 test cases. It's the seed of a larger pipeline library; comments in the
code refer to items on my private roadmap (P1, G5…), summarized under *What's next*.

## Cost

Measured from AWS billing, not estimated: **$5.74** for all of September 2026, and **$0.58** for
December through the 14th. The proof-of-concept EKS cluster ran 43 minutes for about $0.10, and a
Deadline Cloud render cost about 3 cents.

How: the GPU node is destroyed between sessions and rebuilt from AWS's Deep Learning AMI in a few
minutes. A stopped node would still bill ~$8/month for its idle disk. EventBridge Scheduler
force-stops it nightly as a backstop, a daily Lambda alerts (and deliberately can't delete
anything) if an EKS cluster exists, and AWS Budgets, set up in the console, email at two
thresholds.

## How I work with AI tools

I use Claude Code to draft code and explain changes. I review the plan, run the lab exercises and investigate failures. My working repository has a pre-commit scan for secrets, and I check `terraform plan` before applying infrastructure changes. I record unexpected behavior and the checks that caught it in the [troubleshooting notes](docs/traps.md).

## Repo tour

```
terraform/
  network/        persistent VPC and subnets
  guardrails/     persistent: daily "EKS exists" alarm (Lambda)
  aws-gpu-node/   ephemeral GPU node: g4dn.xlarge, k3s, nightly auto-stop
  eks/            ephemeral EKS cluster
  eks-bootstrap/  ArgoCD + External Secrets on EKS (destroyed before eks/)
gitops/           ArgoCD bootstrap, apps, Kyverno policies, monitoring config
pipeline/         labpipe: publish, review, submit + Deadline job templates + tests
runbooks/         GPU node bring-up, with the failures met along the way
drills/           break-on-purpose exercises with timings
docs/             GPU observability write-up, trap catalog
Makefile          the session lifecycle: make up / down / tunnel / context / spend
```

## Work in progress and planned experiments

- **ComfyUI on the GPU node** as a custom image, with model weights treated like any other
  versioned artifact (stored in S3, pulled at start-up) and workflows committed to Git. *In progress.*
- **Planned:** [Run a GPU inference smoke test](docs/frame-inference.md) and record the device, output shape and timing.
- **Planned:** Grow `labpipe` into a proper pipeline library with CI, then a small **FastAPI service**
  for submitting renders and workflows, with tests and a GitOps deployment.
- **Planned:** Track provenance for generated assets (prompt, model digest, seed) and per-show tenancy on
  Kubernetes.

## Notes on this repo

This is a curated export of my private working repo, made by a script that copies a list of
approved files. The AWS account id is replaced with `<ACCOUNT_ID>`, and the Terraform backend
files are omitted (state lives in a versioned S3 bucket with native locking), so the stacks read
as written but won't apply against my account. The private repo keeps the session journal and
my planning notes.

Open to platform, pipeline and production-technology roles.
