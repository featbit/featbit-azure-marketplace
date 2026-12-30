# FeatBit on Azure Marketplace

This guide prepares Azure Kubernetes Service (AKS) for [FeatBit 6.1.5](https://github.com/featbit/featbit/releases/tag/6.1.5) on Azure Marketplace (bundle 1.0.3). Terraform provisions the test environment. PowerShell installs private ingress and initializes PostgreSQL. After installing FeatBit Free or Enterprise through Marketplace, you can [publish selected services](#publish-selected-services) through Azure Load Balancer.

> [!IMPORTANT]
> Use a new, disposable resource group. This example uses small, single-instance data services, demo data and local AKS credentials. Public ingress and the Azure DNS automation still need a live Azure test. Never run these scripts against a production database or shared cluster.

**Already have infrastructure?** Check the [requirements](#what-you-get) and the [Marketplace form](#4-install-from-marketplace). Use your own hostnames, ingress class and credentials. Confirm that PostgreSQL has the [matching schema](https://github.com/featbit/featbit/tree/6.1.5/infra/postgresql/docker-entrypoint-initdb.d) before you install.

**Starting from scratch?** Clone this repository and run steps 1–6 in PowerShell from [terraform-src/](terraform-src/).

```powershell
git clone https://github.com/featbit/featbit-azure-marketplace.git
Set-Location featbit-azure-marketplace/terraform-src
```

**Existing checkout?** If you already provisioned resources from the repository root, keep using the same Terraform state and workspace. Back up your local state and move it, your private `terraform.tfvars` and any cluster credentials in `.local/` into `terraform-src/` before reinitializing. Stop if the plan unexpectedly proposes to recreate the environment.

## Architecture overview

This diagram shows the default private network for **Standard** with [optional HTTPS](#azure-dns-and-tls-options). For **Standalone**, omit Redis and its private endpoint. Solid lines show application traffic. Dotted lines show DNS lookups and certificate management.

```mermaid
flowchart TB
    Clients["Browser or SDK<br/>Private network access"]
    subgraph Azure["Customer Azure subscription"]
        DNS["Azure Private DNS"]
        subgraph VNet["Virtual network · 10.82.0.0/16"]
            LB["Internal load balancer<br/>10.82.0.240"]
            subgraph AKS["AKS cluster"]
                Ingress["Traefik · TLS termination<br/>Configurable replicas"]
                CM["cert-manager"]
                Certs["TLS Secrets"]
                UI["FeatBit UI"]
                API["FeatBit API"]
                ELS["Evaluation Server"]
            end
            PG[("PostgreSQL Flexible Server<br/>Private subnet · TLS 5432")]
            PE["Private endpoint"]
        end
        Cache[("Azure Managed Redis<br/>TLS 10000")]
    end

    Clients -.->|Resolve hostnames| DNS
    Clients -->|HTTPS / WSS| LB
    LB -->|TCP 443| Ingress
    Ingress --> UI
    Ingress --> API
    Ingress --> ELS
    API --> PG
    ELS --> PG
    API --> PE
    ELS --> PE
    PE --> Cache
    Ingress -.->|Reads| Certs
    CM -.->|Updates| Certs
    CM -.-> LE["Let's Encrypt"]
    CM -.->|Writes TXT| PublicDNS["Public DNS · Azure DNS or Cloudflare"]
    LE -.->|DNS-01| PublicDNS

    classDef ingress fill:#dbeafe,stroke:#2563eb,color:#172554
    classDef app fill:#ccfbf1,stroke:#0f766e,color:#134e4a
    classDef storage fill:#f3e8ff,stroke:#9333ea,color:#3b0764
    class LB,Ingress ingress
    class UI,API,ELS app
    class PG,Cache,PE storage
```

Azure Private DNS resolves the UI, API and Evaluation Server hostnames to the same private IP. Traefik routes requests by hostname across the three FeatBit services. SDKs send events over HTTPS and receive flag updates over WSS through the Evaluation Server. Clients on this path need private routing and DNS access. For DNS-01, cert-manager temporarily publishes validation TXT records in public DNS. Both the Azure DNS and customer-supplied certificate paths work without Cloudflare.

For [public ingress](#choose-ingress-access), internet clients connect to a static public IP on Azure Standard Load Balancer. It forwards TCP 443 to a separate Traefik controller that terminates TLS and routes by hostname. All three private routes remain available inside the VNet. You can use any public DNS provider.

## What you get

| Component | Test settings |
| --- | --- |
| Resource groups | Terraform creates `rg-featbit-marketplace-test` in West US 3 by default. AKS creates and manages `<resource_group_name>-nodes-<random suffix>` for nodes, disks and load balancers. Leave both groups for the deployment to create. |
| Network | Isolated VNet `10.82.0.0/16`, no peering. Dedicated AKS and PostgreSQL subnets, plus a private endpoint subnet when Redis is enabled. Pod and service ranges are `10.83.0.0/16` and `10.84.0.0/16`. |
| AKS | Two Linux amd64 `Standard_D4s_v5` nodes with Azure CNI Overlay. Allow about 3.5 free vCPU and 6.5 GiB RAM for FeatBit. By default, the public Kubernetes API is restricted to the operator's IPv4 /32 and AKS-managed addresses. Nodes have outbound access for images and extensions. |
| Ingress | [Internal load balancer](https://learn.microsoft.com/azure/aks/internal-lb) at `10.82.0.240`, Traefik's ingress-nginx provider, class `nginx`. Private DNS records for UI, API and Evaluation Server. |
| Optional Azure DNS and TLS | [Manage A records and certificates](#azure-dns-and-tls-options) using an existing public zone. cert-manager uses AKS Workload Identity to renew certificates for all three hostnames. |
| Optional public ingress | One [static Standard IPv4 address](https://learn.microsoft.com/azure/aks/static-ip) in the AKS node resource group, a public load balancer frontend and a dedicated Traefik release. Budget for the IP, load balancing, traffic and additional pod capacity. |
| PostgreSQL | [Flexible Server with VNet integration](https://learn.microsoft.com/azure/postgresql/network/concepts-networking-private), version 17, B1ms, 32 GiB. Public access disabled, private DNS, TLS and `PG_TRGM` allowed. |
| Optional cache | [Azure Managed Redis with Private Link](https://learn.microsoft.com/azure/redis/private-link), Balanced B0, TLS, access keys, NoCluster, public access disabled, no high availability. |

**Costs start when you create resources.** Both plans incur Azure infrastructure charges. Use **Free** for the first install. Enterprise can incur real software charges even during Preview. Standard and Standalone describe the storage topology and are independent of the Free and Enterprise plans.

## 1. Check the target

Use PowerShell 7.3+, Terraform 1.5+, Azure CLI, kubectl and Helm 3. Git is only needed to clone this repository or use a local FeatBit checkout. Use a fresh copy of this folder and a working directory on protected storage. Local Terraform state contains PostgreSQL credentials, cluster credentials and Redis keys. Keep state, plans, `.local/`, kubeconfigs and private values out of source control, support tickets and shared artifacts.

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

The group check should return `false`. Edit `terraform.tfvars` to match the verified IDs and unused group name. Leave `enable_redis = true` to exercise Standard or choose `false` for Standalone. Changing it to false after provisioning removes the cache and its data.

### AKS API access

By default, `restrict_aks_api_access = true`. Set `operator_ipv4` to the public IPv4 address used by your workstation, without `/32`. Terraform stops the plan if the address is missing.

For a temporary test on a mobile connection with a changing IP, set `restrict_aks_api_access = false` and remove the `operator_ipv4` line from `terraform.tfvars`. This disables [AKS API IP filtering](https://learn.microsoft.com/azure/aks/api-server-authorized-ip-ranges). **Any internet address can then reach the Kubernetes API.** Administrative access still requires credentials. Leave this restriction enabled when publishing FeatBit. The Kubernetes API has its own access policy.

### Choose ingress access

Set `ingress_mode` in `terraform.tfvars` before planning. PostgreSQL and Redis stay private in every mode.

| Mode | Accessible from the internet after publication | Accessible inside the VNet |
| --- | --- | --- |
| `private` (default) | None | UI, API and Evaluation Server |
| `public_api_els` | API and Evaluation Server | UI, API and Evaluation Server |
| `public_all` | UI, API and Evaluation Server | UI, API and Evaluation Server |

Both public modes require three custom hostnames. Replace the example names with your own and keep the same names in the Marketplace form.

```hcl
ingress_mode = "public_api_els"
ingress_hostnames = {
  ui   = "flags.example.com"
  api  = "api.example.com"
  eval = "eval.example.com"
}
```

With `public_api_els`, dashboard users need private network access or the [local tunnel](#https-and-secure-websockets). Use `public_all` when the dashboard must also be reachable over the internet. Plan for a trusted TLS certificate for each exposed hostname. Public ingress accepts HTTPS and WSS on port 443 only. Use existing certificates or DNS-01 validation. HTTP-01 requires port 80.

### Optional sizing

Before provisioning, uncomment only the sizes you want to change in `terraform.tfvars`. The [example](terraform-src/terraform.tfvars.example) shows the defaults from [variables.tf](terraform-src/variables.tf). Use at least two [AKS system pool nodes](https://learn.microsoft.com/azure/aks/use-system-pools) with at least 4 vCPUs and 4 GiB RAM each. B-series VMs are unsupported. Allow enough spare capacity for FeatBit after system workloads. Leave `aks_os_disk_size_gb` unset for automatic sizing. PostgreSQL storage is in MiB, so use `65536` for 64 GiB. If you enable Redis, choose a SKU that supports [`NoCluster`](https://learn.microsoft.com/azure/redis/architecture) with high availability disabled. Review the plan carefully before resizing existing resources, as some changes require replacement.

### Azure DNS and TLS options

Azure Private DNS always resolves the three custom hostnames to `10.82.0.240` inside the VNet. For public DNS, you can configure either or both of these independent options in `terraform.tfvars`.

| Setting | Default | When enabled |
| --- | --- | --- |
| `enable_azure_dns_tls` | `false` | Prepare AKS for [DNS-01 issuance](#issue-certificates-with-azure-dns) and renewal of all three certificates, even in private mode. |
| `manage_azure_dns_records` | `false` | Terraform manages public A records for the selected public hosts. Enable only [after testing the public routes](#create-public-dns-records). |

For either option, use an existing, delegated **public** Azure DNS zone in the same subscription, outside the disposable resource groups. For Azure DNS TLS, the zone must be authoritative for all three hostnames and their `_acme-challenge` TXT records. Check for delegated child zones and CNAMEs that send validation elsewhere. For A records alone, only the published names must belong to it. A [dedicated subdomain](https://learn.microsoft.com/azure/dns/delegate-subdomain) limits the scope of DNS permissions. For the example hostnames above, edit the existing settings before step 2.

```hcl
azure_dns_zone = {
  name                = "example.com"
  resource_group_name = "rg-dns"
}
enable_azure_dns_tls     = true
manage_azure_dns_records = false
```

The Terraform identity needs zone read access and permission to manage A records if selected. For TLS it also needs to create a managed identity, a federated credential and a role assignment on that zone. Terraform enables AKS OIDC and Workload Identity, trusts the `cert-manager` service account in the `cert-manager` namespace and grants the dedicated identity **DNS Zone Contributor** on the zone. This role allows changes across the zone. Limit who can use that service account and request certificates. [Enabling OIDC](https://learn.microsoft.com/azure/aks/use-oidc-issuer) on an existing cluster can briefly interrupt the Kubernetes API and cannot be reversed.

Choose one certificate path. For [existing certificates](#bring-your-own-tls-certificates), leave both TLS options off. Azure DNS TLS and Cloudflare TLS are mutually exclusive. The scripts leave credential and certificate migration to the operator.

### Optional HTTPS with Cloudflare DNS-01

For certificates issued via Cloudflare DNS in any mode, configure the following in `terraform.tfvars` **before** planning. If you already set `ingress_hostnames`, add only `enable_cloudflare_tls = true`. Replace the three example names. Keep the default `.test` names if you are using an internal CA or a local HTTP smoke test.

```hcl
ingress_hostnames = {
  ui   = "test-ui.example.com"
  api  = "test-api.example.com"
  eval = "test-els.example.com"
}
enable_cloudflare_tls = true
```

Azure Private DNS creates one zone per custom hostname. This adds two zones to the default configuration and keeps other names under the parent domain resolvable. Certificate issuance needs no public A records.

With this option on, Terraform outputs a [cert-manager manifest](terraform-src/cloudflare-tls.tf). Complete [the Cloudflare certificate step](#issue-certificates-with-cloudflare) after preparing AKS. Let's Encrypt validates temporary public TXT records through [DNS-01](https://letsencrypt.org/docs/challenge-types/#dns-01-challenge) and publishes the certificate names in [Certificate Transparency logs](https://letsencrypt.org/docs/ct-logs/).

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

For a public mode, review `terraform output public_ingress`. Terraform reserves the IP and lists the public DNS records. Leave `manage_azure_dns_records = false` until you have tested the public routes. If all three HTTPS routes already work privately, go to [publication](#publish-selected-services) after applying the reviewed plan.

## 3. Prepare ingress and the database

> [!IMPORTANT]
> `Prepare-Cluster.ps1` now initializes PostgreSQL by default. For an existing database or an ingress refresh, use `.\Prepare-Cluster.ps1 -SkipDatabase`. This skips SQL downloads, password prompts and database access.

To override the single-pod default, [configure Traefik replicas and resources](#configure-traefik-replicas-and-resources) before running the script.

On a **fresh** server, run these commands from `terraform-src/`. Save a random password of at least 24 alphanumeric characters for `featbitapp` in a password manager. You will need it during Marketplace installation.

```powershell
.\Prepare-Cluster.ps1 -WhatIf
.\Prepare-Cluster.ps1
```

Check the cluster ID and PostgreSQL host before confirming. `-WhatIf` reads the Terraform target and shows the intended action. It skips downloads, password prompts and cluster changes.

The script installs Traefik 43.0.0 using a dedicated kubeconfig, verifies the private ingress IP and prompts for the new application password. It downloads the [12 SQL scripts for FeatBit 6.1.5](https://github.com/featbit/featbit/tree/d2c8fc559268122c71611137a357f3465beac548/infra/postgresql/docker-entrypoint-initdb.d) from `raw.githubusercontent.com` on your workstation. It checks every file against the [pinned SHA-256 digests](terraform-src/Get-FeatBitSchema.ps1) before running any SQL. The scripts stay in memory, so a failed run leaves no downloaded SQL files.

A temporary client pod connects over verified TLS. It checks for an existing `featbit` database or `featbitapp` role and refuses to overwrite either. It runs the scripts in version order, creates the application role and tests its login. **Let the first script create the database.** The helper requests deletion of the temporary namespace on exit. Inspect any partial setup before retrying.

**Optional local SQL source**

If your workstation cannot reach GitHub, run `.\Prepare-Cluster.ps1 -FeatBitRepo C:\path\to\featbit` with a Git checkout containing the original FeatBit 6.1.5 tag. The same integrity checks apply.

### Configure Traefik replicas and resources

The pinned Helm chart defaults to one Traefik pod. To spread traffic across two nodes, append these example settings at the top level of [traefik.yaml](terraform-src/traefik.yaml). Keep the existing provider and internal load balancer settings. Adjust `deployment.replicas` and the per-pod `resources` to fit your workload.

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

Existing WebSockets stay on the original pod until they close. Clients must reconnect if that pod stops. To size the deployment, test sustained WSS connections, flag updates and a burst of reconnects through the private load balancer. Monitor both Traefik and the Evaluation Server. The [local port-forward](#https-and-secure-websockets) reaches a single pod.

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

### Issue certificates with Azure DNS

Use this step only for `enable_azure_dns_tls = true` on a fresh test cluster or a rerun of this setup. If you already operate cert-manager, configure your own [Azure DNS solver with Workload Identity](https://cert-manager.io/docs/configuration/acme/dns01/azuredns/) and supply the resulting Secrets separately. Avoid installing a second controller or changing issuer ownership.

Check all three hostnames. The following step requests **production Let's Encrypt certificates**. [Certificate Transparency](https://letsencrypt.org/docs/ct-logs/) makes even private UI names public. Validation needs only public TXT records. The script skips database and ingress setup.

```powershell
terraform output marketplace
.\Prepare-Cluster.ps1 -ConfigureAzureTls -WhatIf
.\Prepare-Cluster.ps1 -ConfigureAzureTls
$e = terraform output -json environment | ConvertFrom-Json
$k = @('--kubeconfig', (Join-Path $PWD ".local/$($e.cluster_name).yaml"), '--context', $e.cluster_name)
kubectl @k get clusterissuer featbit-azure-letsencrypt
kubectl @k -n featbit get certificates
kubectl @k -n featbit get certificates -o 'custom-columns=NAME:.metadata.name,SECRET:.spec.secretName,RENEW:.status.renewalTime,EXPIRES:.status.notAfter'
```

The script installs cert-manager v1.22.0 via Helm, configures the ClusterIssuer and waits for three Certificates in `featbit`. Confirm the issuer and Certificates are Ready and the Secrets are `featbit-ui-tls`, `featbit-api-tls` and `featbit-els-tls`. Use these names in Marketplace. Leave cert-manager, its identity and zone access in place for [automatic renewal](https://cert-manager.io/docs/usage/certificate/). Check that expiry advances after the scheduled renewal.

The controller uses [public resolvers](https://cert-manager.io/docs/configuration/acme/dns01/#setting-nameservers-for-dns01-self-check) to check TXT records outside the private zones. Allow outbound DNS (UDP and TCP 53) to `8.8.8.8` and `8.8.4.4` and HTTPS to Microsoft Entra ID, Azure Resource Manager and Let's Encrypt. If issuance stalls, verify public delegation, the federated identity and role propagation. Inspect `kubectl @k -n featbit get certificate,certificaterequest,orders.acme.cert-manager.io,challenges.acme.cert-manager.io` before retrying.

### Bring your own TLS certificates

Skip this section if a certificate manager already supplies the Secrets. For a fresh installation, use the `$k` arguments above and PEM files in a protected directory outside the checkout. Supply the certificate chain and matching private key for each hostname.

```powershell
$certDir = Read-Host 'Directory containing ui, api and els PEM pairs'
kubectl @k create namespace featbit --dry-run=client -o yaml | kubectl @k apply -f -
foreach ($service in 'ui', 'api', 'els') {
    kubectl @k -n featbit create secret tls "featbit-$service-tls" `
      --cert "$certDir/$service.crt" --key "$certDir/$service.key"
}
```

For example, `api.crt` must cover the API hostname. Arrange renewal before expiry. Keep private keys out of Git and Terraform.

### Issue certificates with Cloudflare

Run this section only for `enable_cloudflare_tls = true`. Use the same PowerShell session and isolated kubeconfig from step 3. On this fresh test cluster, install [cert-manager](https://cert-manager.io/docs/installation/helm/) once. The public resolvers let its [DNS self-check](https://cert-manager.io/docs/configuration/acme/dns01/) see the validation records outside the private zones. Allow outbound DNS to these resolvers and HTTPS to Cloudflare and Let's Encrypt.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$dnsArgs = @(
    '--set', 'crds.enabled=true',
    '--set-string', 'extraArgs[0]=--dns01-recursive-nameservers-only',
    '--set-string', 'extraArgs[1]=--dns01-recursive-nameservers=1.1.1.1:53\,1.0.0.1:53'
)
helm install cert-manager cert-manager --repo https://charts.jetstack.io --version v1.22.0 `
  --kubeconfig $k[1] --namespace cert-manager --create-namespace --wait --timeout 5m @dnsArgs
kubectl @k create namespace featbit --dry-run=client -o yaml | kubectl @k apply -f -
```

Create a dedicated [Cloudflare API token](https://cert-manager.io/docs/configuration/acme/dns01/cloudflare/) with **Zone DNS Edit** and **Zone Zone Read** for the relevant public zone only. This grants DNS write access across that zone. Limit access to Secrets in the test namespace. Enter the token at the hidden prompt once. Keep it out of Terraform, command arguments and Git.

```powershell
$token = Read-Host 'Cloudflare DNS token' -AsSecureString
try {
    if (!$token.Length) { throw 'Empty Cloudflare token' }
    @{
        apiVersion = 'v1'
        kind = 'Secret'
        metadata = @{ name = 'cloudflare-dns-token' }
        stringData = @{ 'api-token' = [Net.NetworkCredential]::new('', $token).Password }
    } | ConvertTo-Json -Compress | kubectl @k -n featbit create -f -
} finally {
    $token.Dispose()
}
```

Review the hostnames first. Applying this manifest requests **live** certificates. Keep cert-manager and its token available for automatic renewal. To retry, rerun just this block.

```powershell
terraform output marketplace
terraform output -json cloudflare_tls | kubectl @k -n featbit apply -f -
kubectl @k -n featbit wait --for=condition=Ready issuer/featbit-letsencrypt --timeout=2m
kubectl @k -n featbit wait --for=condition=Ready certificate/featbit-ui-tls certificate/featbit-api-tls certificate/featbit-els-tls --timeout=10m
```

Wait for all three certificates before installing FeatBit. If issuance stalls, inspect `kubectl @k -n featbit get issuer,certificate,certificaterequest,orders.acme.cert-manager.io,challenges.acme.cert-manager.io` and check DNS, token permissions and egress.

## 4. Install from Marketplace

Use the preview link while the offer is in Preview, or the Marketplace listing after launch. Select **FeatBit Free**, the target subscription, the test resource group and the cluster shown above. Leave the extension name as `featbit`.

| Form field | Value |
| --- | --- |
| UI / API / Evaluation hostnames | Copy `ui_host`, `api_host` and `eval_host` from `terraform output marketplace`. |
| Ingress class | Use `nginx` in every mode. The Marketplace extension owns the private routes. |
| HTTPS | Enable **Use HTTPS**. The cert-manager step creates the three default TLS Secrets in `featbit`. If supplying your own certificates, enter your matching Secret names. Use HTTP only for the private smoke test in step 5. |
| PostgreSQL | Use the output hostname on port 5432, database `featbit`, user `featbitapp`, your saved app password and `VerifyFull`. Never enter the server admin password. |
| Standard | Use the normal Redis hostname from the output, port 10000, TLS enabled and an access key from your Managed Redis resource in the Azure portal. Keep keys private. |
| Standalone | If Redis was omitted, explicitly select Standalone in the form. |

Review the price and the selected resources before creating the extension. A Marketplace extension is outside Terraform state. Do not also run a FeatBit Helm install.

### Publish selected services

Skip this section for `private`. First verify the three private routes using [step 5](#5-verify-the-customer-path), change any default credentials and check authentication and authorization on the API. **Both public modes expose the API, including its management endpoints.** A private UI alone cannot protect those endpoints. Keep privileged tokens on trusted backends.

From `terraform-src/`, review the target and publish only when ready. The public IP can serve requests as soon as the routes are active, even before DNS changes.

```powershell
terraform output public_ingress
.\Prepare-Cluster.ps1 -PublishIngress -WhatIf
.\Prepare-Cluster.ps1 -PublishIngress
$e = terraform output -json environment | ConvertFrom-Json
$k = @('--kubeconfig', (Join-Path $PWD ".local/$($e.cluster_name).yaml"), '--context', $e.cluster_name)
kubectl @k -n traefik-public get service traefik-public
kubectl @k -n featbit get ingress
```

This step skips database initialization. It installs or updates [Traefik 43.0.0](terraform-src/traefik-public.yaml) as the separate `traefik-public` Helm release in namespace `traefik-public`. Its `featbit-public` class handles only the selected hostnames. Expect three `nginx` Ingresses plus two public Ingresses for `public_api_els` or three for `public_all`. The public routes use the existing FeatBit Services and TLS Secrets. The [public controller's permissions](terraform-src/traefik-public-rbac.yaml) allow it to read Secrets in the `featbit` namespace, including non-TLS Secrets there. Its cluster-wide access is limited to reading nodes and IngressClasses.

### Create public DNS records

Check that the public Service IP matches `public_ip`. Run the [external checks](#check-public-access) with `--resolve` first. Review `terraform output public_ingress` and check for existing records in the authoritative public zone. Choose one owner for each record. **Never overwrite an existing record.** If the names are in use, choose unused names or keep DNS under its existing owner.

* To **manage DNS manually**, keep `manage_azure_dns_records = false`. At any DNS provider, create one A record per entry in `dns_a_records`, all pointing to the same public IP.
* To **use Azure DNS via Terraform**, set [`azure_dns_zone`](#azure-dns-and-tls-options) and change `manage_azure_dns_records` to `true` in `terraform.tfvars`. Run `terraform plan '-out=records.tfplan'`. Expect only two public A records in `public_api_els` or three in `public_all`. Check the zone, record names and IP. Apply the reviewed plan with `terraform apply records.tfplan`.

Leave the private zones unchanged. From outside the VNet, verify that each published name resolves to `public_ip` and repeat the checks using normal DNS. With `public_api_els`, confirm the UI has no public record.

## 5. Verify the customer path

Private DNS resolves inside the VNet. The example creates no VPN or peering. For an end-to-end ingress test, use a client with private routing and DNS resolution to `10.82.0.240`. For HTTPS, the portal defaults to `featbit-ui-tls`, `featbit-api-tls` and `featbit-els-tls`. Use a trusted internal CA for the test names or adapt the DNS names and certificates to your domain.

### HTTPS and secure WebSockets

With private routing, open the UI hostname from `terraform output marketplace` over HTTPS. Traefik terminates TLS on port 443. The SDK event URL uses `https://<eval_host>` and the streaming base URL uses `wss://<eval_host>`. Both use the Evaluation Server certificate. Private clients use the internal ingress even for names that also have public records.

For an HTTPS test from a laptop without VPN, temporarily add the printed line to your hosts file, keep the tunnel open and visit the printed UI URL. This bypasses Azure Private DNS and the load balancer. Use the real hostnames for certificate checks.

```powershell
$m = terraform output -json marketplace | ConvertFrom-Json
"127.0.0.1 $($m.ui_host) $($m.api_host) $($m.eval_host)"
"https://$($m.ui_host)"
kubectl @k -n traefik port-forward --address 127.0.0.1 service/traefik 443:443
```

### Check public access

Skip this test in `private` mode. Stop local tunnels and remove hosts file overrides. From outside the VNet, use the same Terraform workspace to check the IP directly with the intended TLS server name and HTTP host.

```powershell
$pub = terraform output -json public_ingress | ConvertFrom-Json
$m = terraform output -json marketplace | ConvertFrom-Json
foreach ($name in $m.api_host, $m.eval_host) {
    curl.exe -q --noproxy '*' --include --fail --resolve "${name}:443:$($pub.public_ip)" "https://$name/health/liveness"
}
$ui = @('--noproxy', '*', '--resolve', "$($m.ui_host):443:$($pub.public_ip)", "https://$($m.ui_host)/")
if ($pub.ingress_mode -eq 'public_api_els') {
    # Anonymous negative test only. Check routing even behind a default certificate.
    curl.exe -q --insecure --include @ui
} else {
    curl.exe -q --head @ui
}
```

Expect HTTP 200 on both health endpoints with valid certificates. In `public_all`, confirm the UI loads with a valid certificate. In `public_api_els`, expect Traefik to reject the forced UI request with a 404. A login page or redirect to the UI indicates unintended exposure. Use `--insecure` only for this anonymous rejection check. Verify the private UI separately with normal certificate validation.

After DNS propagation, test each published URL normally without `--resolve`. Test an authenticated API request, confirm unauthorized calls to protected endpoints are rejected, and send an event with a client SDK. Keep a streaming connection open through an idle period, change a flag and confirm both live updates and reconnection.

### HTTP smoke test with the default names

Use this shortcut only with the default `.test` names. Keep HTTPS enabled on `.dev` domains. For a local HTTP test, turn off **Use HTTPS** in the installer, use disposable credentials and temporarily map the three names to loopback in your workstation's hosts file.

```text
127.0.0.1 ui.featbit.test api.featbit.test eval.featbit.test
```

```powershell
kubectl @k -n featbit get pods,ingress
kubectl @k -n traefik port-forward --address 127.0.0.1 service/traefik 80:80
```

Local port 80 must be available. Keep the tunnel open and visit `http://ui.featbit.test`. This path bypasses the internal load balancer and private DNS, so verify them separately before recommending this configuration. Never use plain HTTP for production.

### Final checks

* Confirm the extension succeeded, all three deployments are ready and the three private Ingresses are present. Check the API and Evaluation Server at `/health/liveness`.
* Sign in with the test account, change a flag and confirm a connected SDK receives the update. Keep the WebSocket connected for over 60 seconds.
* Record the bundle, plan, topology, test results and any missing steps. Exclude credentials. If reusing the database for another test, skip schema initialization.

### Change or remove public access

Changing Terraform settings alone leaves the Helm routes in place. For either mode change, apply the reviewed plan, rerun `.\Prepare-Cluster.ps1 -PublishIngress` and repeat the [forced UI check](#check-public-access).

* **Add the UI** by selecting `public_all`. If Terraform manages DNS, check that the new UI name is unused before applying. Its DNS record can appear before the route is ready. For manual DNS, add the UI record after verifying the route.
* **Make the UI private** by selecting `public_api_els`. Expect the plan to remove just the managed UI record, or remove a manually managed record at its provider. If Helm rolls back, the previous public UI route can still be active. Removing a DNS record alone does not block requests to the public IP.

To return to `private` or destroy the environment, first remove public records. For Terraform-managed records, set `manage_azure_dns_records = false` while keeping the current public mode and zone. Review and apply the plan to delete only the records created by this stack. Remove manually managed records at their provider. Allow for DNS caching. If you installed the public controller, uninstall its release **before releasing the IP**.

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$cfg = Join-Path $PWD ".local/$($e.cluster_name).yaml"
helm uninstall traefik-public --kubeconfig $cfg --kube-context $e.cluster_name --namespace traefik-public --wait
az network public-ip show --subscription $e.subscription_id -g $e.public_ip_resource_group `
  -n $e.public_ip_name --query '{ip:ipAddress,attachedTo:ipConfiguration.id}' -o json
```

Repeat the IP lookup until `attachedTo` is null. Then set `ingress_mode = "private"` and review and apply the plan to release the IP, or proceed to step 6 for full cleanup. Keep `enable_azure_dns_tls` and the zone configured if the private routes still use these certificates.

## 6. Clean up the disposable environment

For public modes, [remove public access](#change-or-remove-public-access) first. If you used Azure DNS TLS, let outstanding DNS-01 challenges finish before removing cert-manager or its access. On a retained cluster, arrange replacement certificates first. Switching off `enable_azure_dns_tls` removes renewal permissions and can disable Workload Identity for other workloads. Check the plan for those dependencies. OIDC stays enabled. Check that the destroy plan removes the dedicated identity, federated credential and role assignment. Keep the existing public zone, its delegation and unrelated records intact.

If you enabled Cloudflare TLS, let outstanding DNS challenges finish and revoke the dedicated Cloudflare token when retiring the cluster. Terraform does not revoke external credentials.

Stop the tunnel and remove the temporary hosts entries. Uninstall the FeatBit extension in AKS **Extensions + applications** and confirm any paid subscription is stopped. Remove the ingress service first so AKS can release the load balancer.

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$cfg = Join-Path $PWD ".local/$($e.cluster_name).yaml"
helm uninstall traefik --kubeconfig $cfg --kube-context $e.cluster_name --namespace traefik --wait
terraform plan -destroy '-out=cleanup.tfplan'
```

Check every deletion, including the database and cache. After checking that only the disposable stack is targeted, run `terraform apply cleanup.tfplan`. Confirm the test and AKS node resource groups are gone. Securely dispose of the local state, backups, plans and credentials after verification. Never run a separate group-deletion script on this stack.

## ACR images for direct Helm installs

Skip this section for Marketplace installations. For an independent [FeatBit Helm release](https://github.com/featbit/featbit-charts), the [ACR example](helm/values-acr.example.yaml) overrides only the UI, API and Evaluation Server images. Other services and init containers keep their existing settings.

From the repository root, copy the example to `helm/values-acr.local.yaml`. Set the login server and tag for a registry containing all three repositories. Check [AKS pull access](https://learn.microsoft.com/azure/aks/cluster-container-registry-integration) or supply an existing pull secret name. Pass `-f helm/values-acr.local.yaml` after your usual values files. A direct Helm install does not create a Marketplace extension.

## Validate changes without Azure

From `terraform-src/`, run `terraform init -backend=false`, `terraform fmt -check -recursive` and `terraform validate` to check configuration. Run `terraform test` with Terraform 1.7+ for mock plans of both storage topologies, ingress modes, Azure DNS options and invalid inputs. These tests do not check actual regional quotas, private connectivity or Marketplace deployment.

Run `.\tests\Test-AzureDnsTls.ps1` to check the Azure DNS TLS setup locally. Run `.\tests\Test-ClusterBootstrap.ps1` to check the setup scripts with simulated infrastructure and download failures. Add `-Online` to verify the real SQL downloads, execution order, rejection of a modified final script and cleanup on failure. Both modes stub deployment commands and never execute SQL.

To also check the public listener, RBAC and UI selection against the pinned chart, pass a local chart archive. This runs `helm template` offline for both public modes. The example uses the chart cached during preparation. On a fresh checkout, supply the location of your own Traefik 43.0.0 archive.

```powershell
.\tests\Test-ClusterBootstrap.ps1 -TraefikChart .\.local\helm-cache\traefik-43.0.0.tgz
```

## License

[Apache License 2.0](LICENSE)
