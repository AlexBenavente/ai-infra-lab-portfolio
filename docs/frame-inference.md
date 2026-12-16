# GPU inference smoke test

**Proposed lab exercise. No GPU run recorded yet.** Can Kubernetes place a pod on a GPU and can PyTorch execute a pretrained image classifier there? This checks the execution path with a synthetic frame. It does not measure classification accuracy or serving throughput.

Use an existing disposable GPU cluster with the NVIDIA device plugin, a compatible CUDA driver and outbound access to Docker Hub and download.pytorch.org. The job requests one GPU and downloads ResNet-18 weights. Compute charges may apply. Check the context and available capacity first.

```sh
kubectl config current-context
kubectl get nodes -o custom-columns='NAME:.metadata.name,GPU:.status.allocatable.nvidia\.com/gpu'
```

In a lab namespace, run the following once. The timer excludes model download, transfer and warm-up.

```sh
kubectl create -f - <<'YAML'
apiVersion: batch/v1
kind: Job
metadata:
  name: frame-inference
spec:
  backoffLimit: 0
  activeDeadlineSeconds: 600
  ttlSecondsAfterFinished: 900
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      containers:
        - name: classifier
          image: pytorch/pytorch:2.5.1-cuda12.4-cudnn9-runtime
          resources:
            limits:
              nvidia.com/gpu: 1
          command: ["python", "-u", "-c"]
          args:
            - |
              import time
              import torch
              from torchvision.models import resnet18, ResNet18_Weights

              if not torch.cuda.is_available():
                  raise RuntimeError("CUDA unavailable")
              weights = ResNet18_Weights.IMAGENET1K_V1
              model = resnet18(weights=weights).eval().cuda()
              frame = torch.linspace(0, 1, 224).repeat(3, 224, 1)
              batch = weights.transforms()(frame).unsqueeze(0).cuda()
              with torch.inference_mode():
                  model(batch)
                  torch.cuda.synchronize()
                  start = time.perf_counter()
                  for _ in range(100):
                      logits = model(batch)
                  torch.cuda.synchronize()
                  elapsed = time.perf_counter() - start
              if not logits.is_cuda or logits.shape != (1, 1000) or not torch.isfinite(logits).all():
                  raise RuntimeError("Invalid classifier output")
              print(torch.cuda.get_device_name(), torch.__version__, logits.shape)
              print(f"100 forward passes, mean {elapsed * 10:.2f} ms per frame")
YAML
kubectl wait --for=condition=complete job/frame-inference --timeout=610s
kubectl logs job/frame-inference
```

Record the node GPU, PyTorch version, output shape, mean time and job status. The job may finish between DCGM scrapes. A missing utilization spike alone cannot establish failure. For a pending job, check pod scheduling events and GPU allocation. For a failed job, inspect logs for driver, package or download errors.

```sh
kubectl describe pods -l job-name=frame-inference
kubectl delete job frame-inference --ignore-not-found
```

Deleting the job leaves the node running. Follow the lab teardown procedure for any temporary compute.
