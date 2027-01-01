# Architecture overview

[Deployment guide](../README.md) · [Support](../README.md#get-support)

This diagram shows the default private network for **Standard** with [optional HTTPS](dns-and-tls.md#azure-dns-and-tls-options). For **Standalone**, omit Redis and its private endpoint. Solid lines show application traffic. Dotted lines show DNS lookups and certificate management.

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

For [public ingress](terraform.md#choose-ingress-access), internet clients connect to a static public IP on Azure Standard Load Balancer. It forwards TCP 443 to a separate Traefik controller that terminates TLS and routes by hostname. All three private routes remain available inside the VNet. You can use any public DNS provider.

## What you get

| Component | Test settings |
| --- | --- |
| Resource groups | Terraform creates `rg-featbit-marketplace-test` in West US 3 by default. AKS creates and manages `<resource_group_name>-nodes-<random suffix>` for nodes, disks and load balancers. Leave both groups for the deployment to create. |
| Network | VNet `10.82.0.0/16` with an AKS subnet, a PostgreSQL subnet for a new server and a private endpoint subnet when Redis is enabled. Pod and service ranges are `10.83.0.0/16` and `10.84.0.0/16`. Peering is off by default. |
| AKS | Two Linux amd64 `Standard_D4s_v5` nodes with Azure CNI Overlay. Default FeatBit pods request at least 3.5 vCPU and 6.5 GiB RAM. [Check capacity at peak](scaling.md#check-node-capacity-and-verify-changes). By default, the public Kubernetes API is restricted to the operator's IPv4 /32 and AKS-managed addresses. Nodes have outbound access for images and extensions. |
| Ingress | [Internal load balancer](https://learn.microsoft.com/azure/aks/internal-lb) at `10.82.0.240`, Traefik's ingress-nginx provider, class `nginx`. Private DNS records for UI, API and Evaluation Server. |
| Optional Azure DNS and TLS | [Manage A records and certificates](dns-and-tls.md#azure-dns-and-tls-options) using an existing public zone. cert-manager uses AKS Workload Identity to renew certificates for all three hostnames. |
| Optional public ingress | One [static Standard IPv4 address](https://learn.microsoft.com/azure/aks/static-ip) in the AKS node resource group, a public load balancer frontend and a dedicated Traefik release. Budget for the IP, load balancing, traffic and additional pod capacity. |
| PostgreSQL | By default, Terraform creates a [Flexible Server with VNet integration](https://learn.microsoft.com/azure/postgresql/network/concepts-networking-private), version 17, B1ms, 32 GiB. Public access disabled, private DNS, TLS and `PG_TRGM` allowed. With [existing PostgreSQL](aks-existing-postgresql.md), you manage the server, schema and application login. |
| Optional cache | [Azure Managed Redis with Private Link](https://learn.microsoft.com/azure/redis/private-link), Balanced B0, TLS, access keys, NoCluster, public access disabled, no high availability. |

For an existing PostgreSQL server, both the API and ELS need network access and DNS resolution from AKS. Optional `postgres_peering` creates a peering in each direction between VNets in the same subscription and can link an existing private DNS zone to the AKS VNet.

**Costs start when you create resources.** For a first test, choose **Free**. Enterprise can incur software charges even during Preview.

## Keep all services private

1. Use an [internal load balancer](https://learn.microsoft.com/azure/aks/internal-lb) and a private ingress class for **all three** Marketplace routes. Configure private DNS for the UI, API and ELS names to resolve to that load balancer.
2. Give dashboard users and SDK hosts private connectivity and DNS resolution, for example through a VPN or peered network with DNS forwarding. Install certificates trusted by those clients.
3. For the Terraform example, leave `ingress_mode = "private"` and `manage_azure_dns_records = false`. Skip `-PublishIngress`. Verify private access and check that no public controller routes these names.

Private application access and access to the Kubernetes control plane are separate. The example uses a [restricted public AKS API](terraform.md#aks-api-access). If even the hostnames must remain confidential, use private DNS and an internal certificate authority. Publicly trusted certificates can disclose names in Certificate Transparency logs.

## Public ingress

The private controller continues to serve the UI, API and ELS inside the network. A second controller accepts only the hostnames selected by [the public mode](../README.md#choose-who-can-connect). For `public_els`, the public load balancer forwards HTTPS and secure WebSockets to ELS. Dashboard users still need private DNS and routing to both the UI and API. Public DNS records alone cannot enforce this separation.

[Prepare a new test environment](terraform.md) or [check your existing infrastructure](existing-infrastructure.md).
