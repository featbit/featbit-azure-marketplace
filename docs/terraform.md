# Provision dedicated Azure infrastructure for FeatBit with Terraform

[Deployment guide](../README.md) · [Support](../README.md#get-support)

Use Terraform to provision [dedicated Azure resources](architecture.md#what-you-get) for FeatBit in your subscription. The default stack creates AKS, networking, PostgreSQL and Redis. To reuse a database, start with [new AKS and existing PostgreSQL](aks-existing-postgresql.md) before your first plan. Redis is optional in either case. Once the infrastructure is ready, [install FeatBit through Azure Marketplace](marketplace.md).

> [!IMPORTANT]
> Use a new, disposable resource group. The example uses small, single-instance data services, demo data and local AKS credentials. Never run these scripts against a production database or shared cluster.

Supply your own public domain and DNS zone if needed. The default network has no VPN or peering. For existing PostgreSQL, optional `postgres_peering` connects the two VNets in the same subscription and can link the existing private DNS zone to the AKS VNet.

1. [Check the target](#1-check-the-target) and edit `terraform.tfvars`. Choose `enable_redis = false` for PostgreSQL only or `true` for Standard. Choose the [ingress mode](#choose-ingress-access) separately.
2. [Review the plan and provision](#2-review-and-provision), then [prepare ingress and PostgreSQL](#3-prepare-ingress-and-the-database). Choose one certificate path for HTTPS.
3. [Install from Marketplace](marketplace.md), [verify private access](operations.md#verify-the-installation) and publish only the routes you need. When you retire a disposable installation, [clean up its resources](#clean-up-the-disposable-environment).

Run the following in PowerShell, then stay in [terraform-src/](../terraform-src/) for the remaining commands.

```powershell
git clone https://github.com/featbit/featbit-azure-marketplace.git
Set-Location featbit-azure-marketplace/terraform-src
```

**Existing checkout?** If you already provisioned resources from the repository root, keep using the same Terraform state and workspace. Back up your local state and move it, your private `terraform.tfvars` and any cluster credentials in `.local/` into `terraform-src/` before reinitializing. Stop if the plan unexpectedly proposes to recreate the environment.

## 1. Check the target

Use PowerShell 7.3+, Terraform 1.5+, Azure CLI, kubectl and Helm 3. Git is only needed to clone this repository or use a local FeatBit checkout. Use a fresh copy of this folder and a working directory on protected storage. Local Terraform state contains cluster credentials and secrets for data services it creates. Keep state, plans, `.local/`, kubeconfigs and private values out of source control, support tickets and shared artifacts.

* Select an active subscription where you can create resource groups, networks, managed identities, AKS and the data services. For Preview, use a subscription on the publisher's preview list. Verify quota for the selected node size and regional availability of the services.
* The applying identity needs permission to assign Network Contributor on the **new AKS subnet** to the cluster identity. The setup operator needs AKS credentials and permission to install cluster-wide ingress resources and create temporary pods and namespaces. The Marketplace installer needs permission to acquire the offer and create a cluster extension.
* Have the subscription administrator check registration of `Microsoft.Compute`, `Microsoft.Network`, `Microsoft.ManagedIdentity`, `Microsoft.ContainerService` and `Microsoft.KubernetesConfiguration`. For a new PostgreSQL server, include `Microsoft.DBforPostgreSQL`. For Redis, include `Microsoft.Cache`. The provider does not auto-register providers.
* Keep this environment separate from any other setup scripts. Do not mix Terraform ownership with an existing group. Use a suffix such as `rg-featbit-marketplace-test-a` if needed.

Run from the directory containing `versions.tf`. Verify the intended account, tenant, subscription and group before proceeding.

```powershell
$tenant = Read-Host 'Azure tenant ID'
$subscription = Read-Host 'Azure subscription ID'
az login --tenant $tenant
az account show --subscription $subscription --query '{account:user.name,tenant:tenantId,subscription:id}' -o table
az group exists --subscription $subscription --name rg-featbit-marketplace-test
if (!(Test-Path -LiteralPath terraform.tfvars)) { Copy-Item -LiteralPath terraform.tfvars.example -Destination terraform.tfvars }
```

The group check should return `false`. Edit `terraform.tfvars` to match the verified IDs and unused group name. Leave `enable_redis = true` to exercise Standard or choose `false` for Standalone. Changing it to false after provisioning removes the cache and its data.

Choose who manages PostgreSQL before creating the stack. Leave `existing_postgres` unset for a new server, or [supply your existing server and application login](aks-existing-postgresql.md) without a password. Terraform blocks switching between these modes in place. Use a new state and resource group to change modes.

### AKS API access

By default, `restrict_aks_api_access = true`. Set `operator_ipv4` to the public IPv4 address used by your workstation, without `/32`. Terraform stops the plan if the address is missing.

For a temporary test on a mobile connection with a changing IP, set `restrict_aks_api_access = false` and remove the `operator_ipv4` line from `terraform.tfvars`. This disables [AKS API IP filtering](https://learn.microsoft.com/azure/aks/api-server-authorized-ip-ranges). **Any internet address can then reach the Kubernetes API.** Administrative access still requires credentials. Leave this restriction enabled when publishing FeatBit. The Kubernetes API has its own access policy.

### Choose ingress access

Choose from the [four ingress modes](../README.md#choose-who-can-connect). The default `private` keeps all services internal. For public SDK access only, edit the existing settings in `terraform.tfvars` as shown below. Use three names under a domain you control and enter the same names in the Marketplace form.

```hcl
ingress_mode = "public_els"
ingress_hostnames = {
  ui   = "flags.example.com"
  api  = "api.example.com"
  eval = "eval.example.com"
}
```

With `public_els` or `public_api_els`, dashboard users need private network access or the [local tunnel](operations.md#https-and-secure-websockets). Use `public_all` when the dashboard must also be reachable over the internet. Plan for a trusted TLS certificate for each exposed hostname. Public ingress accepts HTTPS and WSS on port 443 only. Use existing certificates or DNS-01 validation. HTTP-01 requires port 80.

### Optional sizing

These inputs size the infrastructure Terraform creates. PostgreSQL sizing settings have no effect when you supply `existing_postgres`. See [Scale FeatBit](scaling.md) for pod counts, CPU, memory and autoscaling.

Before provisioning, uncomment only the sizes you want to change in `terraform.tfvars`. The [example](../terraform-src/terraform.tfvars.example) shows the defaults from [variables.tf](../terraform-src/variables.tf). Use at least two [AKS system pool nodes](https://learn.microsoft.com/azure/aks/use-system-pools) with at least 4 vCPUs and 4 GiB RAM each. B-series VMs are unsupported. Allow enough spare capacity for FeatBit after system workloads. Leave `aks_os_disk_size_gb` unset for automatic sizing. PostgreSQL storage is in MiB, so use `65536` for 64 GiB. If you enable Redis, choose a SKU that supports [`NoCluster`](https://learn.microsoft.com/azure/redis/architecture) with high availability disabled. Review the plan carefully before resizing existing resources, as some changes require replacement.

### Plan certificates before provisioning

Choose [Azure DNS, Cloudflare or your own certificates](dns-and-tls.md) now. Set the required Terraform options **before** reviewing the plan. Leave `manage_azure_dns_records = false` until the public routes have been tested. Private deployments can also use DNS-01 without publishing the application hosts.

## 2. Review and provision

```powershell
terraform init
terraform validate
terraform plan '-out=preview.tfplan'
```

Review the target IDs, group, permissions and billable resources. A fresh plan should only add resources. For an existing installation, keep the same state, workspace and custom hostnames. When enabling public access, expect one new public IP. Stop if the plan would replace the cluster or change the data services or private network. To provision exactly that plan, run the following command. Applying a saved plan starts immediately.

```powershell
terraform apply preview.tfplan
terraform output environment
```

For a public mode, review `terraform output public_ingress`. Terraform reserves the IP and lists the public DNS records. Leave `manage_azure_dns_records = false` until you have tested the public routes. If all three HTTPS routes already work privately, go to [publication](public-ingress.md) after applying the reviewed plan.

## 3. Prepare ingress and the database

> [!IMPORTANT]
> With `existing_postgres`, check that `terraform output environment` shows `postgres_managed = false`. Run the same preparation commands below. The script automatically skips SQL downloads, database access and password prompts. [Verify your schema and application login](existing-infrastructure.md#prepare-your-own-postgresql-database) separately before installing. For an ingress refresh on a stack that created PostgreSQL, use `.\Prepare-Cluster.ps1 -SkipDatabase`.

To override the private ingress controller's single-pod default, [configure Traefik replicas and resources](#configure-traefik-replicas-and-resources) before running the script.

For a **new Terraform-managed server**, save a random password of at least 24 alphanumeric characters for `featbitapp` in a password manager. You will need it during Marketplace installation. Run these commands from `terraform-src/` for either mode.

```powershell
.\Prepare-Cluster.ps1 -WhatIf
.\Prepare-Cluster.ps1
```

Check the cluster ID and PostgreSQL host before confirming. `-WhatIf` reads the Terraform target and shows the intended action. It skips downloads, password prompts and cluster changes.

The script installs Traefik 43.0.0 using a dedicated kubeconfig and verifies the private ingress IP. With existing PostgreSQL, continue to [verify ingress and Redis](#verify-ingress-and-redis).

**Database initialization on a new Terraform-managed server**

The script prompts for the new application password. It downloads the [12 SQL scripts for FeatBit 6.1.5](https://github.com/featbit/featbit/tree/d2c8fc559268122c71611137a357f3465beac548/infra/postgresql/docker-entrypoint-initdb.d) from `raw.githubusercontent.com` on your workstation. It checks every file against the [pinned SHA-256 digests](../terraform-src/Get-FeatBitSchema.ps1) before running any SQL. The scripts stay in memory, so a failed run leaves no downloaded SQL files.

A temporary client pod connects over verified TLS. It checks for an existing `featbit` database or `featbitapp` role and refuses to overwrite either. It runs the scripts in version order, creates the application role and tests its login. **Let the first script create the database.** The helper requests deletion of the temporary namespace on exit. Inspect any partial setup before retrying.

**Optional local SQL source**

If your workstation cannot reach GitHub, run `.\Prepare-Cluster.ps1 -FeatBitRepo C:\path\to\featbit` with a Git checkout containing the original FeatBit 6.1.5 tag. The same integrity checks apply.

### Configure Traefik replicas and resources

The pinned Helm chart defaults to one Traefik pod. To spread traffic across two nodes, append these example settings at the top level of [traefik.yaml](../terraform-src/traefik.yaml). Keep the existing provider and internal load balancer settings. Adjust `deployment.replicas` and the per-pod `resources` to fit your workload.

```yaml
deployment:
  replicas: 2

resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 512Mi

podDisruptionBudget:
  enabled: true
  maxUnavailable: 1

topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: kubernetes.io/hostname
    whenUnsatisfiable: DoNotSchedule
    labelSelector:
      matchLabels:
        app.kubernetes.io/name: traefik
```

With two eligible nodes, the [spread constraint](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/) distributes two replicas 1+1 or three replicas 2+1. In either case, a node failure can leave just one pod running. The disruption budget limits voluntary evictions to one pod at a time.

For a fresh cluster, save your changes before running step 3. To resize an existing installation, run `.\Prepare-Cluster.ps1 -SkipDatabase` from `terraform-src/` after editing the file. Check the **NODE** column in the next step.

Existing WebSockets stay on the original pod until they close. Clients must reconnect if that pod stops. To size the deployment, test sustained WSS connections, flag updates and a burst of reconnects through the private load balancer. Monitor both Traefik and the Evaluation Server. The [local port-forward](operations.md#https-and-secure-websockets) reaches a single pod.

### Verify ingress and Redis

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$k = @('--kubeconfig', (Join-Path $PWD ".local/$($e.cluster_name).yaml"))
kubectl @k -n traefik get service traefik
kubectl @k -n traefik get pods -l app.kubernetes.io/name=traefik -o wide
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

## Continue to Marketplace

For HTTPS, complete **one** option before installing the extension. Use [Azure DNS](dns-and-tls.md#issue-certificates-with-azure-dns), [your own certificates](dns-and-tls.md#bring-your-own-tls-certificates) or [Cloudflare](dns-and-tls.md#issue-certificates-with-cloudflare). Then go to [the Marketplace form](marketplace.md). For an isolated test with the default names and no certificates, review the [HTTP smoke test](operations.md#http-smoke-test-with-the-default-names) first.

After installation, [verify the private routes](operations.md#verify-the-installation). For any public mode, [publish selected services](public-ingress.md) only after verification.

## Clean up the disposable environment

**Only use the following procedure to retire the disposable Terraform environment.**

For public modes, [remove public access](public-ingress.md#change-or-remove-public-access) first. If you used Azure DNS TLS, let outstanding DNS-01 challenges finish before removing cert-manager or its access. On a retained cluster, arrange replacement certificates first. Switching off `enable_azure_dns_tls` removes renewal permissions and can disable Workload Identity for other workloads. Check the plan for those dependencies. OIDC stays enabled. Check that the destroy plan removes the dedicated identity, federated credential and role assignment. Keep the existing public zone, its delegation and unrelated records intact.

If you enabled Cloudflare TLS, let outstanding DNS challenges finish and revoke the dedicated Cloudflare token when retiring the cluster. Terraform does not revoke external credentials.

Stop the tunnel and remove the temporary hosts entries. Uninstall the FeatBit extension in AKS **Extensions + applications** and confirm any paid subscription is stopped. Remove the ingress service first so AKS can release the load balancer.

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$cfg = Join-Path $PWD ".local/$($e.cluster_name).yaml"
helm uninstall traefik --kubeconfig $cfg --kube-context $e.cluster_name --namespace traefik --wait
terraform plan -destroy '-out=cleanup.tfplan'
```

Check every deletion, including any database and cache created by this stack. With `existing_postgres`, the existing server, VNet and DNS zone must remain intact. If configured, expect both VNet peerings and any private DNS link created by this stack to be removed. After checking that only the disposable stack is targeted, run `terraform apply cleanup.tfplan`. Confirm the dedicated FeatBit resource group and the AKS node resource group are gone. Securely dispose of the local state, backups, plans and credentials after verification. Never run a separate group-deletion script on this stack.
