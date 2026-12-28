# FeatBit on Azure Marketplace

This pre-installation guide prepares Azure Kubernetes Service (AKS) for [FeatBit 6.1.5](https://github.com/featbit/featbit/releases/tag/6.1.5) on Azure Marketplace (bundle 1.0.2). Terraform provisions an isolated test environment. PowerShell installs the ingress controller and initializes PostgreSQL. You choose the Free or Enterprise plan and install FeatBit through Marketplace.

> [!IMPORTANT]
> Use a new, disposable resource group. This example uses small, single-instance data services, demo data and local AKS credentials. It has passed local tests with mock providers. A live Azure deployment is still pending. Never run these scripts against a production database or shared cluster.

**Already have infrastructure?** Check the [requirements](#what-you-get) and the [Marketplace form](#4-install-from-marketplace). Use your own hostnames, ingress class and credentials. Confirm that PostgreSQL has the [matching schema](https://github.com/featbit/featbit/tree/6.1.5/infra/postgresql/docker-entrypoint-initdb.d) before you install.

**Starting from scratch?** Clone this repository and run steps 1–6 in PowerShell from [terraform-src/](terraform-src/).

```powershell
git clone https://github.com/featbit/featbit-azure-marketplace.git
Set-Location featbit-azure-marketplace/terraform-src
```

**Existing checkout?** If you already provisioned resources from the repository root, keep using the same Terraform state and workspace. Back up your local state and move it, your private `terraform.tfvars` and any cluster credentials in `.local/` into `terraform-src/` before reinitializing. Stop if the plan unexpectedly proposes to recreate the environment.

## What you get

| Component | Test settings |
| --- | --- |
| Resource groups | Terraform creates `rg-featbit-marketplace-test` in West US 3 by default. AKS creates and manages `<resource_group_name>-nodes-<random suffix>` for nodes, disks and load balancers. Leave both groups for the deployment to create. |
| Network | Isolated VNet `10.82.0.0/16`, no peering. Dedicated AKS and PostgreSQL subnets, plus a private endpoint subnet when Redis is enabled. Pod and service ranges are `10.83.0.0/16` and `10.84.0.0/16`. |
| AKS | Two Linux amd64 `Standard_D4s_v5` nodes with Azure CNI Overlay. Allow about 3.5 free vCPU and 6.5 GiB RAM for FeatBit. The public Kubernetes API is restricted to the operator's IPv4 /32 and AKS-managed addresses. Nodes have outbound access for images and extensions. |
| Ingress | [Internal load balancer](https://learn.microsoft.com/azure/aks/internal-lb) at `10.82.0.240`, Traefik's ingress-nginx provider, class `nginx`. Private DNS records for UI, API and Evaluation Server. |
| PostgreSQL | [Flexible Server with VNet integration](https://learn.microsoft.com/azure/postgresql/network/concepts-networking-private), version 17, B1ms, 32 GiB. Public access disabled, private DNS, TLS and `PG_TRGM` allowed. |
| Optional cache | [Azure Managed Redis with Private Link](https://learn.microsoft.com/azure/redis/private-link), Balanced B0, TLS, access keys, NoCluster, public access disabled, no high availability. |

**Costs start when you create resources.** Both plans incur Azure infrastructure charges. Use **Free** for the first install. Enterprise can incur real software charges even during Preview. Standard and Standalone describe the storage topology and are independent of the Free and Enterprise plans.

## 1. Check the target

Use PowerShell 7.3+, Git, Terraform 1.5+, Azure CLI, kubectl and Helm 3. Use a fresh copy of this folder and a working directory on protected storage. Local Terraform state contains PostgreSQL credentials, cluster credentials and Redis keys. Keep state, plans, `.local/`, kubeconfigs and private values out of source control, support tickets and shared artifacts.

* Select an active subscription where you can create resource groups, networks, managed identities, AKS and the data services. For Preview, use a subscription on the publisher's preview list. Verify quota for the selected node size and regional availability of the services.
* The applying identity needs permission to assign Network Contributor on the **new AKS subnet** to the cluster identity. The setup operator needs AKS credentials and permission to install cluster-wide ingress resources and create temporary pods and namespaces. The Marketplace installer needs permission to acquire the offer and create a cluster extension.
* Have the subscription administrator check registration of `Microsoft.Compute`, `Microsoft.Network`, `Microsoft.ManagedIdentity`, `Microsoft.ContainerService`, `Microsoft.KubernetesConfiguration`, `Microsoft.DBforPostgreSQL` and, for Redis, `Microsoft.Cache`. The provider does not auto-register providers.
* Keep this environment separate from any other setup scripts. Do not mix Terraform ownership with an existing group. Use a suffix such as `rg-featbit-marketplace-test-a` if needed.

Run from the directory containing `versions.tf`. Verify the intended account, tenant, subscription and group before proceeding.

```powershell
$tenant = Read-Host 'Test tenant ID'
$subscription = Read-Host 'Test subscription ID'
az login --tenant $tenant
az account show --subscription $subscription --query '{account:user.name,tenant:tenantId,subscription:id}' -o table
az group exists --subscription $subscription --name rg-featbit-marketplace-test
if (!(Test-Path -LiteralPath terraform.tfvars)) { Copy-Item -LiteralPath terraform.tfvars.example -Destination terraform.tfvars }
```

The group check should return `false`. Edit `terraform.tfvars` to match the verified IDs, unused group name and your public egress IPv4 address. Leave `enable_redis = true` to exercise Standard or choose `false` for Standalone. Changing it to false after provisioning removes the cache and its data.

### Optional sizing

Before provisioning, uncomment only the sizes you want to change in `terraform.tfvars`. The [example](terraform-src/terraform.tfvars.example) shows the defaults from [variables.tf](terraform-src/variables.tf). Use at least two [AKS system pool nodes](https://learn.microsoft.com/azure/aks/use-system-pools) with at least 4 vCPUs and 4 GiB RAM each. B-series VMs are unsupported. Allow enough spare capacity for FeatBit after system workloads. Leave `aks_os_disk_size_gb` unset for automatic sizing. PostgreSQL storage is in MiB, so use `65536` for 64 GiB. If you enable Redis, choose a SKU that supports [`NoCluster`](https://learn.microsoft.com/azure/redis/architecture) with high availability disabled. Review the plan carefully before resizing existing resources, as some changes require replacement.

## 2. Review and provision

```powershell
terraform init
terraform validate
terraform plan '-out=preview.tfplan'
```

Review the target IDs, group, permissions and billable resources. A fresh plan should only add resources. Stop if anything is being changed or destroyed. To provision exactly that plan, run the following command. Applying a saved plan starts immediately.

```powershell
terraform apply preview.tfplan
terraform output environment
```

## 3. Prepare ingress and the database

Clone only the matching release, or supply an existing FeatBit checkout containing that tag. Save a strong random password for the `featbitapp` application login in a password manager. Use at least 24 alphanumeric characters to avoid connection-string and shell delimiters.

```powershell
git clone --branch 6.1.5 --depth 1 https://github.com/featbit/featbit.git .local/featbit
./Prepare-Cluster.ps1 -FeatBitRepo .local/featbit -WhatIf
./Prepare-Cluster.ps1 -FeatBitRepo .local/featbit
```

Confirm the displayed cluster ID. The helper uses a dedicated kubeconfig, installs Traefik 43.0.0, verifies its private IP and prompts for the new app password. A temporary client pod connects to PostgreSQL over verified TLS. It runs the [12 pinned schema scripts](https://github.com/featbit/featbit/tree/6.1.5/infra/postgresql/docker-entrypoint-initdb.d) in version order, creates the application role and tests its login. The first script creates the database. **Do not create it first.** The helper refuses an existing database or application role, and requests deletion of its temporary namespace on exit. Investigate partial setup before retrying. Run `./Prepare-Cluster.ps1` without `-FeatBitRepo` to refresh credentials and ingress only.

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$k = @('--kubeconfig', (Join-Path $PWD ".local/$($e.cluster_name).yaml"))
kubectl @k -n traefik get service traefik
terraform output marketplace
```

The Service's `EXTERNAL-IP` column should show the **private** address `10.82.0.240`. For Standard, check that the Redis endpoint resolves inside the VNet and accepts TLS before entering a key. Run this from the same PowerShell session.

```powershell
if ($e.redis_name) {
    $redis = (terraform output -json marketplace | ConvertFrom-Json).redis
    kubectl @k -n traefik run redis-check --rm -i --restart=Never --image=redis:7-alpine --command -- redis-cli -h $redis.host -p $redis.port --tls --sni $redis.host --cacert /etc/ssl/certs/ca-certificates.crt PING
}
```

An authentication-required response is expected because this probe sends no key. A timeout, DNS failure or certificate error needs investigation. The application install tests authenticated access.

## 4. Install from Marketplace

Use the preview link while the offer is in Preview, or the Marketplace listing after launch. Select **FeatBit Free**, the target subscription, the test resource group and the cluster shown above. Leave the extension name as `featbit`.

| Form field | Value |
| --- | --- |
| UI / API / Evaluation hostnames | `ui.featbit.test`, `api.featbit.test`, `eval.featbit.test` |
| Ingress class | `nginx` |
| HTTPS | For a loopback-only smoke test see below. For HTTPS use trusted certificates for all three names and matching TLS Secrets in namespace `featbit`. |
| PostgreSQL | Use the output hostname on port 5432, database `featbit`, user `featbitapp`, your saved app password and `VerifyFull`. Never enter the server admin password. |
| Standard | Use the normal Redis hostname from the output, port 10000, TLS enabled and an access key from your Managed Redis resource in the Azure portal. Keep keys private. |
| Standalone | If Redis was omitted, explicitly select Standalone in the form. |

Review the price and the selected resources before creating the extension. A Marketplace extension is outside Terraform state. Do not also run a FeatBit Helm install.

## 5. Verify the customer path

Private DNS resolves inside the VNet. The example creates no VPN, peering or publicly accessible app endpoint. For an end-to-end ingress test, use a client with private routing and DNS resolution to `10.82.0.240`. For HTTPS, the portal defaults to `featbit-ui-tls`, `featbit-api-tls` and `featbit-els-tls`. Use a trusted internal CA for the test names or adapt the DNS names and certificates to your domain.

For a short local demo without VPN or certificates, choose **Use HTTPS off** in the installer, use disposable credentials only and temporarily map the three names to loopback in your workstation's hosts file.

```text
127.0.0.1 ui.featbit.test api.featbit.test eval.featbit.test
```

```powershell
kubectl @k -n featbit get pods,ingress
kubectl @k -n traefik port-forward --address 127.0.0.1 service/traefik 80:80
```

Local port 80 must be available. Keep the tunnel open and visit `http://ui.featbit.test`. This path bypasses the internal load balancer and private DNS, so verify them separately before recommending this configuration. Never use plain HTTP for production.

* Confirm the extension succeeded, all three deployments are ready and there are three ingresses. Check the API and Evaluation Server at `/health/liveness`.
* Sign in with the test account, change a flag and confirm a connected SDK receives the update. Keep the WebSocket connected for over 60 seconds.
* Record the bundle, plan, topology, test results and any missing steps. Exclude credentials. If reusing the database for another test, skip schema initialization.

## 6. Clean up the disposable environment

Stop the tunnel and remove the temporary hosts entries. Uninstall the FeatBit extension in AKS **Extensions + applications** and confirm any paid subscription is stopped. Remove the ingress service first so AKS can release the load balancer.

```powershell
helm uninstall traefik --kubeconfig $k[1] --namespace traefik --wait
terraform plan -destroy '-out=cleanup.tfplan'
```

Check every deletion, including the database and cache. After checking that only the disposable stack is targeted, run `terraform apply cleanup.tfplan`. Confirm the test and AKS node resource groups are gone. Securely dispose of the local state, backups, plans and credentials after verification. Never run a separate group-deletion script on this stack.

## ACR images for direct Helm installs

Skip this section for Marketplace installations. For an independent [FeatBit Helm release](https://github.com/featbit/featbit-charts), the [ACR example](helm/values-acr.example.yaml) overrides only the UI, API and Evaluation Server images. Other services and init containers keep their existing settings.

From the repository root, copy the example to `helm/values-acr.local.yaml`. Set the login server and tag for a registry containing all three repositories. Check [AKS pull access](https://learn.microsoft.com/azure/aks/cluster-container-registry-integration) or supply an existing pull secret name. Pass `-f helm/values-acr.local.yaml` after your usual values files. A direct Helm install does not create a Marketplace extension.

## Validate changes without Azure

From `terraform-src/`, run `terraform init -backend=false`, `terraform fmt -check -recursive` and `terraform validate` to check configuration. Run `terraform test` with Terraform 1.7+ for mock plans of both topologies and invalid inputs. These tests do not check actual regional quotas, private connectivity or Marketplace deployment.

## License

[Apache License 2.0](LICENSE)
