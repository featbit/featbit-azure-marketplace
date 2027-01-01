# Provision AKS and networking with your existing PostgreSQL

[Deployment guide](../README.md) · [Marketplace wizard](marketplace.md) · [Support](../README.md#get-support)

Use this path when you have a PostgreSQL server and need an AKS cluster. Terraform creates a dedicated resource group, AKS, a virtual network (VNet), private application DNS and optional Redis. The preparation script installs Traefik. You install FeatBit through Marketplace after verifying database access.

> [!IMPORTANT]
> Start with a **fresh Terraform state and unused resource group**. Set `existing_postgres` before the first plan. Omitting it creates a PostgreSQL server. Terraform blocks switching between an existing and a Terraform-managed server in the same environment. For an existing AKS cluster, [use your own infrastructure](existing-infrastructure.md) instead.

## 1. Prepare the database and Azure account

- Ask your database administrator to [prepare the FeatBit schema and application login](existing-infrastructure.md#prepare-your-own-postgresql-database). Back up an existing FeatBit database and check the schema version. For a new database on an existing server, check `pg_trgm` and review the initialization scripts first. Terraform and the preparation script leave the server, data, extensions, users and firewall untouched.
- Get the server hostname that matches its TLS certificate, port, database name and application username. Keep the application password in your password manager. **Do not put a password or connection string in Terraform.**
- Use PowerShell 7.3+, Git, Terraform 1.5+, Azure CLI, kubectl and Helm 3. Check [Azure permissions, quotas and provider registration](terraform.md#1-check-the-target) for the resources you will create. Use protected storage for state, plans and cluster credentials. This example uses a dedicated test cluster and incurs Azure charges.

Run in a new directory. Check the tenant and subscription and confirm the group check returns `false`.

```powershell
git clone https://github.com/featbit/featbit-azure-marketplace.git
Set-Location featbit-azure-marketplace/terraform-src
$tenant = Read-Host 'Azure tenant ID'
$subscription = Read-Host 'Azure subscription ID'
az login --tenant $tenant
az account show --subscription $subscription --query '{account:user.name,tenant:tenantId,subscription:id}' -o table
az group exists --subscription $subscription --name rg-featbit-marketplace-test-byopg
Copy-Item -LiteralPath terraform.tfvars.example -Destination terraform.tfvars
```

## 2. Configure AKS and the existing server

Edit `terraform.tfvars`. Replace the sample values with your own. Use your workstation's public egress IPv4 address for AKS administration. Use the actual application login, even if it differs from the wizard default.

```hcl
tenant_id           = "<tenant GUID>"
subscription_id     = "<subscription GUID>"
resource_group_name = "rg-featbit-marketplace-test-byopg"
location            = "westus3"
operator_ipv4       = "<your public IPv4 address>"
enable_redis        = false
ingress_mode        = "private"

existing_postgres = {
  host     = "my-server.postgres.database.azure.com"
  username = "featbitapp"
  database = "featbit"
  port     = 5432
}
```

Only `host` and `username` are required in `existing_postgres`. The defaults are `featbit` and `5432`. To create a **new private Azure Managed Redis** instance, set `enable_redis = true` (the repository default). Leave it `false` for PostgreSQL only. Choose [private or public access](terraform.md#choose-ingress-access) and [DNS and TLS](dns-and-tls.md) before planning. Publishing FeatBit services does not grant AKS access to PostgreSQL.

## 3. Connect AKS to PostgreSQL

Check for address conflicts before provisioning. The example uses `10.82.0.0/16` for the VNet, `10.82.0.0/24` for AKS nodes, `10.83.0.0/16` for pods and `10.84.0.0/16` for services. Stop if these overlap your connected networks. Choose one connection method.

**Private VNet in the same subscription.** If your network owner approves peering, add the following block to `terraform.tfvars`. Use the actual VNet and existing private DNS zone for your server. You need permission to create peerings on both VNets and a link on the zone.

```hcl
postgres_peering = {
  vnet_name                            = "vnet-data"
  resource_group_name                  = "rg-data"
  private_dns_zone_name                = "private.postgres.database.azure.com"
  private_dns_zone_resource_group_name = "rg-dns"
}
```

This adds **two-way routing between VNets**. Review network security rules on both sides and restrict database traffic to the required sources and port. The optional [private DNS zone link](https://learn.microsoft.com/en-us/azure/postgresql/network/concepts-networking-private) lets the new VNet resolve the server name. The zone resource group defaults to the VNet's resource group. Omit both DNS fields if you manage resolution separately.

**Customer-managed connectivity.** Omit `postgres_peering`. After provisioning, give your network team the `vnet_id` from `terraform output environment` to arrange routing, DNS and firewall access. For a public database endpoint, restrict access to the cluster's actual outbound addresses. The public Traefik ingress IP is for incoming requests.

## 4. Review the plan and prepare ingress

```powershell
terraform init
terraform validate
terraform plan '-out=aks.tfplan'
```

Review the plan before applying. Expect AKS, private networking, your chosen optional resources and `postgres_managed = false` in `environment`. Stop if the plan includes a PostgreSQL server, a delegated PostgreSQL subnet, a PostgreSQL configuration change, an admin password or unexpected deletions. Check both peerings and any DNS link against the approved resource groups. Applying a saved plan starts immediately.

```powershell
terraform apply aks.tfplan
terraform output environment
terraform output marketplace
```

Confirm the cluster ID, database hostname and `postgres_managed = false`. Complete any customer-managed networking, then run the preparation script.

```powershell
.\Prepare-Cluster.ps1 -SkipDatabase -WhatIf
.\Prepare-Cluster.ps1 -SkipDatabase
```

The script skips database initialization automatically for existing PostgreSQL, even without `-SkipDatabase`. It never needs a database password in this mode. [Verify Traefik and optional Redis](terraform.md#verify-ingress-and-redis).

## 5. Verify the login from AKS and install FeatBit

Use an approved PostgreSQL client inside the cluster. This example starts a temporary client pod and prompts for the application password. Enter it only at the `psql` prompt. The read-only query checks access to a FeatBit table without returning data.

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$pg = (terraform output -json marketplace | ConvertFrom-Json).postgres
$k = @('--kubeconfig', (Join-Path $PWD ".local/$($e.cluster_name).yaml"), '--context', $e.cluster_name)
kubectl @k -n traefik run featbit-pg-check --rm -it --restart=Never --image=postgres:17-alpine `
  --env=PGSSLMODE=verify-full --env=PGSSLROOTCERT=/etc/ssl/certs/ca-certificates.crt `
  --command -- psql -X -W -h $pg.host -p $pg.port -U $pg.username -d $pg.database `
  -v ON_ERROR_STOP=1 -c 'SELECT 1 FROM public.environments LIMIT 0'
```

Expect `(0 rows)`. Resolve DNS, timeout, certificate, login or schema errors before continuing. Use a client and FeatBit containers that trust the server's certificate authority. Confirm write permissions separately with your database administrator.

1. [Prepare certificates](terraform.md#continue-to-marketplace) and open the [Marketplace wizard](marketplace.md). On **Basics**, select the new AKS resource group. On **Cluster**, select the cluster in `terraform output marketplace`.
2. Copy the three hostnames and ingress class. On **PostgreSQL**, copy the `postgres` fields including `username` and `VerifyFull`, then enter the application password.
3. On **Redis**, match `tier` to **Standalone** or **Standard**. For Standard, provide the Redis endpoint and key. Complete [scaling and review](marketplace.md), then [verify private access](operations.md#verify-the-installation) before [publishing selected routes](public-ingress.md).

When retiring this cluster, [review the cleanup plan](terraform.md#clean-up-the-disposable-environment). It should remove any peerings and DNS link created by this stack, including those in existing resource groups. Your PostgreSQL server, databases, existing VNet and DNS zone remain under your control.
