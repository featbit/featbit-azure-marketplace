# FeatBit on Azure Marketplace

Run FeatBit in your own Azure subscription. The Marketplace extension installs the dashboard (UI), management API and Evaluation Server (ELS) on Azure Kubernetes Service (AKS). SDKs connect to ELS for flags, events and streaming updates.

[Installation wizard](docs/marketplace.md) · [Scaling](docs/scaling.md) · [Troubleshooting](docs/operations.md#troubleshooting) · [Support](#get-support)

## Choose your starting point

| Your setup | Where to start | On the Redis tab |
| --- | --- | --- |
| PostgreSQL, but no AKS | [Provision AKS and networking with Terraform using your existing PostgreSQL](docs/aks-existing-postgresql.md) | **Standalone** for PostgreSQL only or **Standard** if you enable Redis |
| PostgreSQL and AKS, without Redis | [Deploy with PostgreSQL only](docs/postgresql-only.md) | Switch to **Standalone (PostgreSQL only)** |
| PostgreSQL, AKS and Redis | [Deploy with PostgreSQL and Redis](docs/postgresql-and-redis.md) | Keep **Standard (PostgreSQL + Redis)** |
| Starting from scratch | [Provision dedicated Azure infrastructure for FeatBit with Terraform](docs/terraform.md) | Use the `tier` from `terraform output marketplace` |

If you already have PostgreSQL and need AKS, set `existing_postgres` **before your first Terraform plan** in a fresh state. Otherwise Terraform provisions a new PostgreSQL server. Your database administrator prepares the FeatBit schema and application login on an existing server.

**PostgreSQL is required. Redis is optional.** Standalone uses PostgreSQL for storage and messaging. It still supports multiple replicas of all three services. Standard adds Redis for caching and messaging. Choose either topology on either plan.

Free has no software charge. Enterprise is billed per installation and requires [license activation](docs/marketplace.md#activate-enterprise). Azure infrastructure costs apply to both.

## Choose who can connect

The dashboard calls the API from the browser. SDKs can use ELS while both the UI and management API stay private.

| Internet access needed | Terraform `ingress_mode` | Services reachable from the internet |
| --- | --- | --- |
| None | `private` (default) | None |
| SDKs only | `public_els` | ELS |
| SDKs and management API clients | `public_api_els` | ELS and API |
| SDKs, API clients and dashboard users | `public_all` | ELS, API and UI |

In the Terraform example, all three private routes remain available. Terraform provisions data services privately. Your existing PostgreSQL server keeps its own access rules. [Compare the network paths](docs/architecture.md) or [publish and verify selected routes](docs/public-ingress.md). If you run your own controllers, see [existing infrastructure](docs/existing-infrastructure.md).

## Installation and operations

1. Follow the [guide for your setup](#choose-your-starting-point). Choose [DNS and certificates](docs/dns-and-tls.md) before provisioning.
2. Follow the [Marketplace wizard](docs/marketplace.md). Review [replicas, autoscaling and pod resources](docs/scaling.md) for each service.
3. [Verify the installation](docs/operations.md) privately before publishing any routes. See [updates](docs/operations.md#updates) and [cleanup for disposable resources](docs/terraform.md#clean-up-the-disposable-environment).

## Get support

Visit [FeatBit support](https://www.featbit.co/support) or email [contact@featbit.co](mailto:contact@featbit.co) with the failing step and a redacted error. Never share credentials, kubeconfigs or Terraform state.

[Local validation](docs/validation.md) · [Direct Helm installs](helm/README.md) · [Apache License 2.0](LICENSE)
