# Scale FeatBit

[Deployment guide](../README.md) · [Support](../README.md#get-support)

Choose the number of pods and the CPU and memory for each pod independently for the UI, API and Evaluation Server (ELS). Both storage tiers use these defaults.

| Service and setting prefix | Pods | CPU / memory requested per pod | CPU / memory limit per pod |
| --- | --- | --- | --- |
| UI (`ui`) | 1 fixed | 500m / 512Mi | 1000m / 2Gi |
| API (`api`) | 3–10 automatic | 500m / 1Gi | 1500m / 3Gi |
| Evaluation Server (`els`) | 3–10 automatic | 500m / 1Gi | 2000m / 4Gi |

## Choose settings in the wizard

The **Scaling** tab follows **Redis** in the [Marketplace wizard](marketplace.md) for the upcoming 1.0.4 bundle. If you use 1.0.3, skip to [settings after installation](#change-settings-after-installation).

Enter whole numbers without units in each service section. Leave the defaults in any section you don't need to change.

| Control | How to use it |
| --- | --- |
| **Enable autoscaling** off | Set **Fixed replicas** to the number of pods to run. The starting values are 1 for UI and 3 each for API and ELS. |
| **Enable autoscaling** on | Set **Minimum replicas** and **Maximum replicas**. The minimum cannot exceed the maximum. All replica fields accept 1–9,999. |
| **CPU target (%)**, **Memory target (%)** | Enter 1–100 for each. These percentages refer to requests. API and ELS default to 80% for both. Enabling UI autoscaling starts with 1–10 pods, 60% CPU and 70% memory. |
| **CPU request (m)**, **CPU limit (m)** | Enter 1–999,999 millicores per pod. Enter `500` for half a CPU. |
| **Memory request (MiB)**, **Memory limit (MiB)** | Enter 1–9,999,999 MiB per pod. Enter `2048` for 2 GiB. |

Keep each request at or below its limit. Check [available node capacity](#check-node-capacity-and-verify-changes) before submitting. The wizard cannot reserve capacity on your cluster.

**Example for more SDK traffic.** Keep the UI and API defaults. In **Evaluation Server**, enable autoscaling, set the range to `4`–`12` and set CPU and memory targets to `70` and `75`. For each pod, set CPU request and limit to `750` and `2500`, and memory request and limit to `2048` and `5120`. At the maximum, ELS alone requests 9 vCPU and 24 GiB.

## Change settings after installation

The [Horizontal Pod Autoscaler (HPA)](https://kubernetes.io/docs/concepts/workloads/autoscaling/horizontal-pod-autoscale/) adjusts each enabled service independently based on average CPU and memory use compared with requests. Kubernetes uses the larger replica recommendation. Resource metrics must be available. A fixed `replicaCount` applies only when autoscaling is disabled for that service.

In Azure Portal, open **AKS → Settings → Extensions + applications → your FeatBit extension** and review the [configuration settings](https://learn.microsoft.com/azure/aks/deploy-marketplace). Record the current values before editing. Add or update only the nonsecret keys for your chosen change, preserve the other settings and save. These are example changes, independent of each other.

| Goal | Extension settings |
| --- | --- |
| Run two UI pods | `ui.autoscaling.enabled=false`, `ui.replicaCount=2` |
| Keep the API at four pods | `api.autoscaling.enabled=false`, `api.replicaCount=4` |
| Let ELS run between four and twelve pods | `els.autoscaling.enabled=true`, `els.autoscaling.minReplicas=4`, `els.autoscaling.maxReplicas=12` |
| Adjust ELS utilization targets | `els.autoscaling.targetCPUUtilizationPercentage=70`, `els.autoscaling.targetMemoryUtilizationPercentage=75` |

The same keys work with any of the prefixes `ui`, `api` and `els`. For example, to change just the ELS range with the [Azure CLI](https://learn.microsoft.com/cli/azure/k8s-extension#az-k8s-extension-update), verify the target and available capacity first. Use the existing extension name. Test changes outside production before rolling them out. The example uses the Azure CLI `k8s-extension` extension and PowerShell.

```powershell
$target = @(
    '--subscription', (Read-Host 'Subscription ID'),
    '--resource-group', (Read-Host 'AKS resource group'),
    '--cluster-type', 'managedClusters',
    '--cluster-name', (Read-Host 'AKS cluster name'),
    '--name', (Read-Host 'Extension name, usually featbit')
)
az k8s-extension show @target --query '{id:id,type:extensionType,state:provisioningState}' -o table
```

Confirm the extension belongs to the intended cluster and is healthy. This next command changes the running extension.

```powershell
az k8s-extension update @target `
  --configuration-settings els.autoscaling.enabled=true `
  --configuration-settings els.autoscaling.minReplicas=4 `
  --configuration-settings els.autoscaling.maxReplicas=12 --output none
```

Keep these settings on the extension. Direct changes to Deployments or HPAs can be overwritten by reconciliation or upgrades. Leave protected settings untouched when resizing.

## Scale up CPU and memory

Change per-pod [requests and limits](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/) using the same extension settings. For example, to give each ELS pod more capacity, set these four keys together. Replace `els` with `api` or `ui` for another service.

```text
els.resources.requests.cpu=750m
els.resources.requests.memory=2Gi
els.resources.limits.cpu=2500m
els.resources.limits.memory=5Gi
```

Here `750m` means 0.75 CPU. Requests affect scheduling and the HPA utilization calculation. Limits cap use. Allow room for a rolling update when changing resources. Watch latency, CPU throttling, memory and SDK reconnects during the rollout.

## Check node capacity and verify changes

At the defaults, the seven application pods request **3.5 vCPU and 6.5 GiB**. At both autoscaling maxima, the 21 pods request **10.5 vCPU and 20.5 GiB**, before system pods, ingress or rollout headroom. The example's two 4-vCPU nodes cannot accommodate that peak.

Size your node pool separately or configure the [AKS cluster autoscaler](https://learn.microsoft.com/azure/aks/cluster-autoscaler). The Terraform example uses a fixed `aks_node_count` and `aks_vm_size`. Review the plan before resizing. [Traefik replicas](terraform.md#configure-traefik-replicas-and-resources) control ingress capacity only.

With the correct kubeconfig, verify that the extension succeeded, the deployments are ready and the HPA targets have values. With the Terraform example, add `@k` after `kubectl` using [the dedicated kubeconfig](terraform.md#verify-ingress-and-redis).

```powershell
kubectl config current-context
kubectl -n featbit get deployments,hpa
kubectl -n featbit top pods
kubectl -n featbit get events --sort-by=.lastTimestamp
```

If pods remain Pending, check scheduling events and available CPU and memory. If targets stay unknown, verify the resource metrics API. Test under representative traffic and repeat a flag update with a connected SDK. To reverse a sizing change, restore the previous extension settings and check readiness again.
