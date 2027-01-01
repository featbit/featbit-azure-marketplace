# Use existing infrastructure

[Deployment guide](../README.md) · [Support](../README.md#get-support)

If you have PostgreSQL and need a new cluster, follow [Create AKS with existing PostgreSQL](aks-existing-postgresql.md). If you already have both AKS and PostgreSQL, skip the Terraform and bootstrap scripts and choose your setup below.

- [PostgreSQL only](postgresql-only.md) covers the schema, application login and switching the installer to Standalone.
- [PostgreSQL and Redis](postgresql-and-redis.md) covers Redis connectivity, authentication and the Standard connection fields.

## AKS and network checklist

| Check | What you need |
| --- | --- |
| AKS | Subscription, resource group and cluster name. Use Linux amd64 nodes with enough [CPU and memory](scaling.md) for the selected replicas plus rollout capacity. The defaults request 3.5 vCPU and 6.5 GiB at minimum. Check the [AKS Marketplace prerequisites](https://learn.microsoft.com/azure/aks/deploy-marketplace), permission to install extensions, image pull access and the availability of the `featbit` namespace. Plan for one installation per cluster. |
| Ingress | One NGINX-compatible class serving all three hosts. Use an **internal** class for any mixed or private setup. Confirm that your controller handles that class and supports long-lived WebSockets. |
| DNS and TLS | Three distinct names, for example `flags.example.com`, `api.example.com` and `eval.example.com`. Point private DNS to your internal controller. Prepare matching `kubernetes.io/tls` Secrets in `featbit` and arrange renewal. Verify that only intended public routes exist. |

## Prepare your own PostgreSQL database

Check DNS, routing, firewall rules and server certificate trust from AKS. The Marketplace extension expects the schema to exist before the first pod starts. Have your database administrator check which case applies.

**Existing FeatBit database.** Back it up and verify the schema for the target release. The complete 6.1.3, 6.1.4 and 6.1.5 schemas already match 6.1.6. For older databases, review the intervening migrations and apply only the missing ones in order. Never rerun the initial setup on an existing database.

**New database on an existing server**

1. Check that the name `featbit` is available. On Azure Database for PostgreSQL Flexible Server, add `PG_TRGM` to the [extension allowlist](https://learn.microsoft.com/azure/postgresql/extensions/how-to-allow-extensions) while preserving existing entries.
2. Review the [6.1.6 SQL files](https://github.com/featbit/featbit/tree/6.1.6/infra/postgresql/docker-entrypoint-initdb.d), including seed data. Use `psql` with an authorized setup account, starting in `postgres`. The first file, `v0.0.0.sql`, creates and connects to `featbit`.
3. Run the remaining files in [version order](../terraform-src/Get-FeatBitSchema.ps1) through `v6.1.0.sql` in the same session, with `featbit` selected. There are 12 scripts in total. Stop on any error.

**Application permissions.** Use a separate application login for either case. The [example grants](../terraform-src/Initialize-Database.ps1) include database `CONNECT`, schema `USAGE`, table `SELECT`, `INSERT`, `UPDATE`, `DELETE` and sequence `USAGE`, `SELECT` in the dedicated FeatBit database. Test the login against the FeatBit tables from the cluster network. Enter **that login and password** on the PostgreSQL tab.

## Install with your own controllers

Use the [private access checklist](architecture.md#keep-all-services-private) for an internal deployment. To publish a subset, install with a private class, verify all three hosts privately and add a separate route for each approved public hostname. Keep the UI and API private if only SDKs need internet access. If you already route all three names publicly, select the matching class in the wizard and restrict access according to your security policy.

Complete [the Marketplace wizard](marketplace.md) before adding the extra routes. The Terraform scripts use their own state and should not be pointed at this cluster.

## Publish only the Evaluation Server

For a cluster you manage yourself, you can implement the equivalent of `public_els` with a separate [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/). If using the Terraform example, follow [the automated route](public-ingress.md) instead of applying this manifest.

1. [Install privately](architecture.md#keep-all-services-private) with real hostnames and trusted certificates. Remove any other public routes to the API and UI.
2. Provide a **separate** internet-facing controller behind a public load balancer on TCP 443. It must handle only its own ingress class, support HTTPS and WSS, and reject unmatched hosts. Keep the three original Marketplace Ingresses on the internal controller.
3. Check `kubectl config current-context` and `kubectl -n featbit get ingress,service` against your target. Inspect the existing ELS Ingress with `kubectl -n featbit get ingress featbit-els-ingress -o yaml`. Use its **actual** hostname, TLS Secret and backend Service in the example below. Replace `public-traefik` with your own public class.

Save this example as `els-public.yaml` for a Traefik controller with a `websecure` entrypoint. Adapt the annotations for other controllers. Manage this [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/) separately from the extension.

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: customer-els-public
  namespace: featbit
  labels:
    featbit.co/exposure: public
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
    traefik.ingress.kubernetes.io/router.tls: "true"
spec:
  ingressClassName: public-traefik
  tls:
    - hosts: [eval.example.com]
      secretName: featbit-els-tls
  rules:
    - host: eval.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: featbit-els
                port:
                  number: 80
```

Review `kubectl diff -f els-public.yaml`. When ready, apply the reviewed manifest through your cluster deployment process. The route can take traffic immediately. From outside the private network, replace the example names and test **all three** against the public IP before adding DNS.

```powershell
$ip = Read-Host 'Public ingress IPv4 address'
curl.exe -q --noproxy '*' --fail --include --resolve "eval.example.com:443:${ip}" https://eval.example.com/health/liveness
# Anonymous rejection checks only, even when the controller returns a default certificate
curl.exe -q --noproxy '*' --insecure --include --resolve "api.example.com:443:${ip}" https://api.example.com/health/liveness
curl.exe -q --noproxy '*' --insecure --include --resolve "flags.example.com:443:${ip}" https://flags.example.com/
```

Expect ELS to return HTTP 200 with a valid certificate. Confirm the controller rejects both other hosts, for example with its default 404. A FeatBit login page, API health response or application authentication challenge means the service is reachable. Stop and fix routing. Use `--insecure` only for these anonymous negative checks.

Publish **only** the ELS A record to that IP. Keep the UI and API on private DNS. Repeat the ELS check without `--resolve`, then test a flag update over WSS and an event over HTTPS from an external SDK. To withdraw access, remove this customer-managed route and its public record, then repeat the rejection checks.
