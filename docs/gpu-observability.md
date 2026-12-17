# GPU observability on a k3s cluster

I wired GPU telemetry from an NVIDIA Tesla T4 into Prometheus and Grafana on a single-node k3s
cluster, with two alerts: one for hardware health, and one for a GPU that's being paid for and
not used.

**Stack:** k3s v1.36 · NVIDIA GPU Operator · DCGM Exporter · kube-prometheus-stack · Grafana
**Built:** 2026-09-19
**Files:** [`gitops/values/monitoring.yaml`](../gitops/values/monitoring.yaml),
[`gitops/manifests/monitoring/`](../gitops/manifests/monitoring/)

---

## The problem

My GPU node costs **$0.526/hr** whether it's computing or idle. Kubernetes can tell me a GPU is
*allocated*. It can't tell me whether it's being *used*. The gap between those two is money, and on
a shared cluster it's also capacity nobody else can get.

## What I built

The GPU Operator already runs DCGM Exporter (NVIDIA's Data Center GPU Manager, exposed as
Prometheus metrics on port 9400). It was publishing; nothing was collecting. Three pieces closed
the loop:

1. **kube-prometheus-stack**, configured for k3s ([`monitoring.yaml`](../gitops/values/monitoring.yaml))
2. **A ServiceMonitor** that points Prometheus at DCGM Exporter in another namespace
   ([`dcgm-servicemonitor.yaml`](../gitops/manifests/monitoring/dcgm-servicemonitor.yaml))
3. **Two PrometheusRules**, one for hardware and one for cost
   ([`gpu-alerts.yaml`](../gitops/manifests/monitoring/gpu-alerts.yaml))

### Recorded readings

The Grafana dashboard shows the Tesla T4 at idle. Black bars in both screenshots hide infrastructure identifiers.

![Grafana showing Tesla T4 temperature, power draw and clock speed](images/grafana_dashboard.png)

| Grafana DCGM panel | Mean | Last | Maximum |
| --- | ---: | ---: | ---: |
| GPU temperature | 32.6 °C | 32 °C | 33 °C |
| GPU power usage | 14.9 W | 15 W | 15 W |
| GPU SM clock | 300 MHz | 300 MHz | 300 MHz |

### Prometheus alert checks

| Alert | Condition during the test | Observed value | State |
| --- | --- | ---: | --- |
| `GPUAllocatedButIdle` | A pod held the GPU while average utilization stayed below 5% | 0% | Firing |
| `GPUTemperatureHigh` | Temperature above a temporary 25 °C threshold for five minutes | 32 °C | Firing |

The temperature test exercised the alert at normal idle temperature. I restored the [80 °C threshold](../gitops/manifests/monitoring/gpu-alerts.yaml) afterward.

![Prometheus showing GPUTemperatureHigh and GPUAllocatedButIdle firing together during the test](images/firing_alert.png)

## The idle-GPU alert

A temperature alert is the obvious one. The one I care about is cost:

```promql
avg_over_time(DCGM_FI_DEV_GPU_UTIL{exported_pod!=""}[30m]) < 5
```

It fires when a pod holds `nvidia.com/gpu` but the GPU has averaged under 5% utilization for 30
minutes (then `for: 5m` before it fires). Either a job finished and nobody cleaned up the pod, or
the workload is stuck waiting on data instead of computing. Meanwhile the scheduler reports the GPU
as fully allocated.

The `exported_pod` filter matters. DCGM attributes GPU usage to the pod using it, but it exports
that as a label called `pod`, which collides with the `pod` label the ServiceMonitor adds for the
exporter's own pod. Prometheus keeps both by renaming the scraped one to `exported_pod`:

| Label | Means |
|---|---|
| `pod="nvidia-dcgm-exporter-h9rw9"` | the exporter |
| `exported_pod="gpu-hold"` | the pod actually holding the GPU |

Filtering on it does three things. It drops the unattributed series DCGM also emits, it puts the
offending pod's name in the alert, and it saves a join against kube-state-metrics: if DCGM has
attributed the GPU to a pod, that pod has it allocated.

## Settings that bit me, or would have

**`serviceMonitorSelectorNilUsesHelmValues: false`.** By default kube-prometheus-stack only picks
up ServiceMonitors carrying its own Helm release labels. Left at the default, it ignores the DCGM
ServiceMonitor silently: no error, no warning, no data. `ruleSelectorNilUsesHelmValues` does the
same to alert rules.

**Control-plane scrapers off.** k3s runs the controller-manager, scheduler, etcd and kube-proxy
inside one process, not as separate static pods. The chart assumes upstream Kubernetes and would
create four targets that are permanently `down`. I didn't want red on my own dashboard that I'd
learn to ignore.

**Storage on `local-path`**, k3s's built-in provisioner on the node's EBS volume, instead of the
chart's ephemeral default. When I built this, the node was stopped between sessions and the metrics
survived. Since 2026-10-24 the node is destroyed instead (see Limitations).

**Grafana's admin password comes from a Secret I create by hand**, never from Git.

## Proving the alerts fire

An alert that has never fired is a guess. I made both fire:

- **`GPUAllocatedButIdle`:** I ran a pod that requests `nvidia.com/gpu` and only runs `sleep`,
  which is exactly the waste case. The alert went `Inactive → Pending → Firing`.
- **`GPUTemperatureHigh`:** the T4 idles around 32°C and nothing I run gets it near 80°C. I
  lowered the threshold to 25°C, watched it fire, and put it back.

Before writing either rule, I checked every metric name and label value against live data. An
empty Prometheus result means either "no data right now" or "this query can never match", and an
alert built on the second one looks healthy forever.

## Limitations

- **Single node, single GPU.** The idle alert relies on DCGM's per-pod attribution, not a
  node-level join. On a multi-node cluster I'd need an explicit join on `hostname`/`node`.
- **It depends on attribution.** If a GPU Operator upgrade breaks DCGM's pod attribution, the idle
  alert goes quiet instead of firing wrongly. I'd re-check it after every upgrade.
- **No routing.** Alerts reach Alertmanager but don't go anywhere (email, chat). That's planned
  with the inference-serving work.
- **No history between sessions.** The node is destroyed after every session now, and the
  metrics go with its volume. Fine for a lab; in production I'd ship them to remote storage.
- **Grafana's "GPU Power Total" panel reads ~461 W** while the card draws ~15 W (it's a 70 W
  card). The stock dashboard seems to sum over the time range instead of showing the current
  value. I noted it and didn't fix it.

## Related

- [`runbooks/gpu-node-bringup.md`](../runbooks/gpu-node-bringup.md): building the node, and the
  GPU Operator/k3s containerd failure that came before this
