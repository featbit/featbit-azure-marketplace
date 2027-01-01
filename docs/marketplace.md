# Install from Marketplace

[Deployment guide](../README.md) · [Support](../README.md#get-support)

**Before you select a cluster**

- **Already have PostgreSQL, but not AKS?** [Provision AKS and networking with your existing PostgreSQL](aks-existing-postgresql.md).
- **Already have PostgreSQL and AKS?** [Deploy with PostgreSQL only](postgresql-only.md) or [deploy with PostgreSQL and Redis](postgresql-and-redis.md).
- **Starting from scratch?** [Provision dedicated Azure infrastructure with Terraform](terraform.md).

Use the preview link for an authorized preview subscription. Once the offer is available to you, you can also open your AKS cluster in Azure Portal, go to **Settings → Extensions + applications → Add** and search for **FeatBit**. Choose **FeatBit Free** or **FeatBit Enterprise** and check the price before continuing.

For a Terraform installation, run `terraform output environment` and `terraform output marketplace` from `terraform-src/`. For your own infrastructure, use the values from [your checklist](existing-infrastructure.md). Both paths use the same wizard.

| Azure tab | What to enter |
| --- | --- |
| **Basics** | Select the subscription and resource group **containing AKS**. For Terraform, use `subscription_id` and `resource_group` from `environment`. Avoid the AKS node resource group. |
| **Cluster** | Choose your AKS cluster (`cluster` in the Marketplace output). Keep the extension name `featbit` for the supplied scripts and examples. The namespace is `featbit`. In the 1.0.6 wizard, leave **Enable automatic minor and patch upgrades** unchecked to [schedule updates yourself](operations.md#updates). |
| **Hostnames and TLS** | Enter just the three lowercase DNS names, without scheme, path or port. Map UI → `ui_host`, API → `api_host`, Evaluation Server → `eval_host`. Enter your actual ingress class. The Terraform example uses `nginx` for **every** mode, including when a second controller will publish selected routes. |
| **PostgreSQL** | Enter the hostname, port, database and application username from `terraform output marketplace` → `postgres` or your database administrator. Use `VerifyFull` with a trusted certificate matching the hostname. For a new Terraform-managed server, use **`featbitapp`** and the password saved during setup. For [existing PostgreSQL](existing-infrastructure.md#prepare-your-own-postgresql-database), use your own application login and its password. Keep the admin password out of the form. |
| **Redis** | For PostgreSQL only select **Standalone (PostgreSQL only)**. The Redis fields disappear. For **Standard (PostgreSQL + Redis)** enter the hostname (`redis.host`), TLS port (`redis.port`, typically `10000`) and access key or password. Enable **Use TLS**. In the 1.0.6 wizard, leave **Allow administrative Redis commands** off unless [Redis Cluster readiness](postgresql-and-redis.md#redis-cluster-readiness) requires it. |
| **Scaling** | For each service choose a fixed pod count or autoscaling with a minimum, maximum and CPU and memory targets. Enter [per-pod requests and limits](scaling.md) in millicores and MiB. If your installer is still on 1.0.3, this tab is absent. Use the existing extension settings after installation. |
| **Monitoring** | Leave **Enable OpenTelemetry** off unless an OTLP collector is reachable from AKS. If enabled, enter its real endpoint and matching protocol, typically gRPC on `4317` or HTTP/protobuf on `4318`. |
| **Environment variables** | Leave all three grids empty for a normal install. Add only service-specific settings that the form does not already provide. Values appear in Kubernetes Deployments. Keep credentials and scaling keys out of these grids. |
| **Review + create** | Check the plan, charges, target cluster, hostnames, PostgreSQL username, storage tier and sizing. Submit once. Wait for the extension to reach **Succeeded**, then [verify the installation](operations.md#verify-the-installation). |

The two checkboxes are included in the 1.0.6 submission. If your Preview still shows 1.0.4, neither checkbox appears. That installer enables automatic extension upgrades and uses the default Redis client permissions.

## Hostnames and TLS details

- **Use HTTPS** for all normal installs. Enter the names of the Secrets in `featbit`. The defaults are `featbit-ui-tls`, `featbit-api-tls` and `featbit-els-tls`. Use HTTP only for the isolated [smoke test](operations.md#http-smoke-test-with-the-default-names).
- **Public URLs (optional)** can stay blank even for public services. FeatBit builds the API and ELS URLs from the hostnames and HTTPS setting. Override them only if clients use different addresses, for example through a gateway. These fields do not create DNS records or open routes.
- **Sign-in token signing** defaults to **HS256** and **Generate in the cluster**. For a managed key, create the Secret in `featbit` first and select **Use an existing Kubernetes Secret**. Use `jwt-key` for HS256 or `private.pem` and `public.pem` for RS256 or ES256. These keys are separate from TLS certificates.

The AKS extension owns the FeatBit release outside Terraform state. Do not install a second copy with Helm. For a private installation, continue to [verification](operations.md#verify-the-installation). For mixed access, start with all three routes private and verify them before publishing.

## Activate Enterprise

Open **Workspace → License** after installation. Send the Workspace ID and Azure subscription ID privately to [contact@featbit.co](mailto:contact@featbit.co). Paste the returned license into that page. For SSO, then configure the identity provider in the workspace. Free needs no license key.
