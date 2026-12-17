TF_DIR       := terraform/aws-gpu-node
EKS_DIR      := terraform/eks
EKS_BOOT_DIR := terraform/eks-bootstrap
REGION       := us-east-1
SSH_KEY      := $(HOME)/.ssh/lab-key
KUBE_CONTEXT := gpu-node

# Resolved lazily from remote state, so nothing here hardcodes an instance id.
INSTANCE_ID = $(shell cd $(TF_DIR) && terraform output -raw instance_id 2>/dev/null)
PUBLIC_IP   = $(shell aws ec2 describe-instances --instance-ids $(INSTANCE_ID) --region $(REGION) \
                --query 'Reservations[].Instances[].PublicIpAddress' --output text 2>/dev/null)

.DEFAULT_GOAL := help
.PHONY: help up down status ip ssh kubeconfig context tunnel tunnel-down eks-up eks-apps eks-down eks-verify spend

help:
	@echo "make up         CREATE the GPU node (BILLS \$$0.526/hr; self-provisions)"
	@echo "make down       DESTROY the GPU node (ongoing cost then \$$0)"
	@echo "make status     instance state + public IP"
	@echo "make ip         print current public IP"
	@echo "make ssh        ssh to the node"
	@echo "make kubeconfig merge k3s config into ~/.kube/config as context '$(KUBE_CONTEXT)'"
	@echo "make context    show contexts and which one is active"
	@echo "make tunnel     ssh-forward localhost:6443 -> k3s API (needed for kubectl)"
	@echo "make tunnel-down  close the tunnel"
	@echo ""
	@echo "make eks-up     create the EKS cluster (BILLS ~\$$0.10/hr, cannot be paused)"
	@echo "make eks-apps   re-apply the app-of-apps bootstrap"
	@echo "make eks-down   destroy it, then verify none remain"
	@echo "make eks-verify confirm no EKS clusters exist"
	@echo ""
	@echo "make spend      month-to-date AWS cost"

# create/destroy, NOT start/stop. The node was stopped between sessions until
# 2026-10-24, which cost ~$8/mo for an idle 100GB volume. It is now built from
# AWS's Deep Learning Base AMI with user_data, so recreating it is cheap and
# the ongoing cost between sessions is $0.
up:
	@terraform -chdir=$(TF_DIR) apply
	@echo ""
	@echo "  BILLING NOW: \$$0.526/hr. Node self-provisions in ~3 min"
	@echo "  (driver ships in the AMI; user_data adds toolkit + k3s)."
	@echo "  Verify provisioning finished:  make ssh  ->  cat /var/log/ai-infra-lab-provisioned"
	@echo "  Run 'make down' when finished."

down:
	@terraform -chdir=$(TF_DIR) destroy
	@echo ""
	@echo "  destroyed. GPU node ongoing cost: \$$0"

status:
	@aws ec2 describe-instances --instance-ids $(INSTANCE_ID) --region $(REGION) \
	  --query 'Reservations[].Instances[].{State:State.Name,Type:InstanceType,IP:PublicIpAddress,AZ:Placement.AvailabilityZone}' \
	  --output table

ip:
	@echo $(PUBLIC_IP)

ssh:
	@ssh -i $(SSH_KEY) -o StrictHostKeyChecking=accept-new ubuntu@$(PUBLIC_IP)

# Fetched unmodified: the endpoint stays 127.0.0.1, which the k3s API server
# cert already covers. Rewriting it to the public IP fails cert verification,
# because that IP is not in the cert SANs -- and it changes every stop/start.
# Reach it through `make tunnel` instead.
#
# Merged into ~/.kube/config as a named context rather than left in a separate
# file behind KUBECONFIG. An unset KUBECONFIG silently falls back to the kind
# cluster, which looks plausible and answers every command -- that cost an hour
# on 2026-09-19. A persistent named context cannot drift between terminals.
kubeconfig:
	@mkdir -p $(HOME)/.kube
	@cp -n $(HOME)/.kube/config $(HOME)/.kube/config.bak 2>/dev/null || true
	@ssh -i $(SSH_KEY) -o StrictHostKeyChecking=accept-new ubuntu@$(PUBLIC_IP) \
	  'sudo cat /etc/rancher/k3s/k3s.yaml' > /tmp/k3s-lab.yaml
	@KUBECONFIG=/tmp/k3s-lab.yaml kubectl config rename-context default $(KUBE_CONTEXT) >/dev/null
	@# New config FIRST: on duplicate keys the earlier file wins, so a rebuilt
	@# cluster's fresh certs must take precedence over the stale merged copy.
	@KUBECONFIG=/tmp/k3s-lab.yaml:$(HOME)/.kube/config kubectl config view --flatten > /tmp/kubeconfig-merged
	@mv /tmp/kubeconfig-merged $(HOME)/.kube/config
	@chmod 600 $(HOME)/.kube/config
	@rm -f /tmp/k3s-lab.yaml
	@kubectl config use-context $(KUBE_CONTEXT) >/dev/null
	@echo "merged into ~/.kube/config, context '$(KUBE_CONTEXT)' is now active"
	@echo "no KUBECONFIG export needed -- this persists across terminals"
	@echo "NOTE: unset any existing KUBECONFIG in open shells, it overrides this"

# Which cluster am I about to talk to? Check this before anything destructive.
context:
	@kubectl config get-contexts

# Keeps the Kubernetes API off the public internet entirely.
# The [s]sh bracket is load-bearing: pkill -f matches whole command lines,
# including the shell make spawns for this recipe. A literal 'ssh...' pattern
# matches that shell and kills make itself.
tunnel:
	@pkill -f '[s]sh.*-L 6443:127.0.0.1:6443' >/dev/null 2>&1 || true
	@ssh -i $(SSH_KEY) -o StrictHostKeyChecking=accept-new -L 6443:127.0.0.1:6443 -N -f ubuntu@$(PUBLIC_IP)
	@echo "tunnel up: localhost:6443 -> $(PUBLIC_IP):6443"

tunnel-down:
	@pkill -f '[s]sh.*-L 6443:127.0.0.1:6443' >/dev/null 2>&1 && echo "tunnel closed" || echo "no tunnel running"

# --- EKS -------------------------------------------------------------------
# EKS cannot be stopped, only deleted. There is no `make down` equivalent and
# no EventBridge rule that can pause a control plane. $0.10/cluster-hour runs
# whether or not the cluster has nodes, is in use, or is even reachable.
eks-up:
	@# Guard: a stale allowed_cidr means the API endpoint rejects you, which
	@# presents as a timeout rather than a permission error.
	@CUR=$$(curl -s --max-time 10 https://checkip.amazonaws.com); \
	 SET=$$(grep -oE '[0-9.]+/32' $(EKS_DIR)/terraform.tfvars 2>/dev/null | cut -d/ -f1); \
	 if [ "$$CUR" != "$$SET" ]; then \
	   echo "  !! allowed_cidr is $$SET but your IP is $$CUR"; \
	   echo "  !! fix: echo 'allowed_cidr = \"$$CUR/32\"' > $(EKS_DIR)/terraform.tfvars"; \
	   exit 1; \
	 fi
	@terraform -chdir=$(EKS_DIR) apply
	@echo ""
	@echo "  cluster up. bootstrapping ESO + ArgoCD ..."
	@terraform -chdir=$(EKS_BOOT_DIR) apply
	@# Refresh the context. An alias is a snapshot, not a binding: it survives
	@# the cluster it describes, and a stale endpoint shows up as DNS NXDOMAIN.
	@aws eks update-kubeconfig --name $$(terraform -chdir=$(EKS_DIR) output -raw cluster_name) \
	  --region $(REGION) --alias eks-lab >/dev/null
	@echo "  kubeconfig refreshed -> context 'eks-lab'"
	@$(MAKE) --no-print-directory eks-apps
	@echo ""
	@echo "  BILLING NOW: ~\$$0.10/hr control plane + node. There is no pause."
	@echo "  Run 'make eks-down' BEFORE you finish, not tomorrow."

# App-of-apps bootstrap: the only cluster state applied by hand, and the only
# thing ArgoCD cannot deliver for itself. Everything after this arrives via Git.
eks-apps:
	@kubectl --context eks-lab apply -f gitops/bootstrap/project.yaml
	@kubectl --context eks-lab apply -f gitops/bootstrap/root.yaml
	@echo "  app-of-apps applied. watch: kubectl --context eks-lab get applications -n argocd -w"

eks-down:
	@# Reverse dependency order: the bootstrap stack reads the eks stack's
	@# state, so destroying eks first would leave bootstrap unable to resolve
	@# its providers and unable to clean up after itself.
	@terraform -chdir=$(EKS_BOOT_DIR) destroy
	@terraform -chdir=$(EKS_DIR) destroy
	@echo ""
	@$(MAKE) --no-print-directory eks-verify

# The check that matters. Terraform reporting success is not proof: a partial
# destroy, a stale state file, or a cluster created outside Terraform all look
# fine from `terraform destroy` and still bill.
eks-verify:
	@if [ -n "$$(aws eks list-clusters --region $(REGION) --query 'clusters' --output text)" ]; then \
	  echo "  *** EKS CLUSTERS STILL EXIST — STILL BILLING ***"; \
	  aws eks list-clusters --region $(REGION) --query 'clusters' --output text; \
	  exit 1; \
	else \
	  echo "  confirmed: no EKS clusters in $(REGION)"; \
	fi

# Cost Explorer API bills $0.01 per request. Negligible, but not free.
# Since 2026-12-16 this account is the MANAGEMENT account of an AWS
# Organization, where Cost Explorer returns the whole Organization's bill. The
# filter keeps it to this account, so other member accounts' spend is not
# counted as the lab's.
spend:
	@aws ce get-cost-and-usage \
	  --time-period Start=$$(date -u +%Y-%m-01),End=$$(date -u -d tomorrow +%Y-%m-%d) \
	  --granularity MONTHLY --metrics UnblendedCost \
	  --filter "{\"Dimensions\":{\"Key\":\"LINKED_ACCOUNT\",\"Values\":[\"$$(aws sts get-caller-identity --query Account --output text)\"]}}" \
	  --query 'ResultsByTime[].Total.UnblendedCost.Amount' --output text
