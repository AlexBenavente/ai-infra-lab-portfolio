data "aws_iam_role" "ssm_reader" {
  name = var.ssm_reader_role_name
}

# ======================================================= External Secrets ===
# ESO reads the deploy key from SSM and materialises it as a Kubernetes Secret.
# The value never passes through Terraform state -- Terraform creates only the
# plumbing. That is the entire reason for choosing ESO over having Terraform
# read SSM and create the Secret itself, which would write a private key into
# the state file in plaintext.

resource "kubernetes_namespace" "external_secrets" {
  metadata {
    name = "external-secrets"
    labels = {
      owner = "lab"
    }
  }
}

# MUST exist before the ESO pods start. Pod Identity injects credentials at
# ADMISSION, so a pod admitted before its association exists never gets them
# and never picks them up retroactively -- while the association looks
# perfectly healthy in the console. This cost a debugging detour on 2026-10-23.
resource "aws_eks_pod_identity_association" "external_secrets" {
  cluster_name    = local.cluster_name
  namespace       = kubernetes_namespace.external_secrets.metadata[0].name
  service_account = "external-secrets"
  role_arn        = data.aws_iam_role.ssm_reader.arn
}

resource "helm_release" "external_secrets" {
  name       = "external-secrets"
  repository = "https://charts.external-secrets.io"
  chart      = "external-secrets"
  # Exact, not a range: the helm provider 3.x rejects constraints, and pinning
  # exactly is correct anyway -- "2.14.*" would silently install a different
  # chart on a re-apply months from now.
  version   = "2.14.0"
  namespace = kubernetes_namespace.external_secrets.metadata[0].name

  # Blocks until the CRDs and webhooks are actually serving. Without this the
  # ClusterSecretStore below races the CRD and fails on first apply.
  wait    = true
  timeout = 600

  depends_on = [aws_eks_pod_identity_association.external_secrets]
}

# ============================================================ secret wiring ===

resource "kubernetes_namespace" "argocd" {
  metadata {
    name = "argocd"
    labels = {
      owner = "lab"
    }
  }
}

# ESO custom resources, as a LOCAL HELM CHART rather than kubernetes_manifest.
#
# kubernetes_manifest validates against the cluster API at PLAN time, and these
# are ESO CRs whose CRDs do not exist until the ESO release above installs them
# in this same apply. The plan fails with "no matches for kind" before anything
# runs, and depends_on cannot help because the problem is plan-time, not
# ordering. Helm performs no such validation.
#
# Rejected alternatives: a third-party kubectl provider (works, but adds a
# non-HashiCorp dependency), `-target` two-phase applies (a documented escape
# hatch, not a workflow), and `kubectl apply` from the Makefile (reintroduces
# exactly the imperative cluster management GitOps exists to remove).
resource "helm_release" "eso_config" {
  name      = "eso-config"
  chart     = "${path.module}/charts/eso-config"
  namespace = kubernetes_namespace.argocd.metadata[0].name

  values = [yamlencode({
    region             = var.region
    argocdNamespace    = kubernetes_namespace.argocd.metadata[0].name
    deployKeyParameter = var.deploy_key_parameter
    repoUrl            = var.repo_url
  })]

  depends_on = [helm_release.external_secrets]
}

# =================================================================== ArgoCD ===
# Installed by Helm rather than the raw install.yaml used on kind, so the
# version is pinned and declared.
#
# Deliberately NOT waiting for the repo secret: ArgoCD will start, fail to
# reach the repo, and recover on its next poll once ESO materialises it.
# Eventual consistency is correct here, and seeing that transient error once
# makes it familiar rather than alarming.
resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "10.11.6"
  namespace  = kubernetes_namespace.argocd.metadata[0].name

  wait    = true
  timeout = 900

  # Trimmed to fit. EKS caps pods per node by ENI capacity, not CPU or memory
  # -- a t3.medium allows 17 total, and kube-system + ESO + a full ArgoCD
  # exceeded it, leaving application-controller permanently Pending with
  # "Too many pods". These three are genuinely unused here, so turning them
  # off is correct rather than merely expedient:
  #   dex           -- SSO provider; this cluster uses the local admin account
  #   notifications -- no webhooks or triggers configured
  #
  # applicationSet is deliberately NOT disabled: this chart version has no
  # `enabled` key for it, so the value was silently doing nothing. It is wanted
  # anyway once the GPU node and EKS coexist and apps need targeting per
  # cluster. replicas=0 would work but is a hack, and it fits once prefix
  # delegation raises the pod ceiling.
  values = [yamlencode({
    dex           = { enabled = false }
    notifications = { enabled = false }
  })]

  depends_on = [helm_release.eso_config]
}
