# Use existing AKS, PostgreSQL and Redis

[Deployment choices](../README.md#choose-your-starting-point) · [Support](../README.md#get-support)

Choose **Standard** to use Redis for caching and messaging. PostgreSQL still stores FeatBit data.

## 1. Check Redis from the AKS network

1. Get the Redis hostname and TLS port from your Redis instance. Confirm that it accepts an access key or password. The wizard has no field for a Redis username or Microsoft Entra identity.
2. From a client on the AKS network, resolve the hostname and connect over TLS. For a private endpoint, confirm the name resolves to its private address.
3. Use your Redis client to authenticate with the credential FeatBit will use and run `PING`. Expect `PONG`. If you see `NOAUTH` or `WRONGPASS`, resolve the authentication issue before installing.

If Redis is unavailable and you want to use PostgreSQL alone, follow the [Standalone guide](postgresql-only.md).

## 2. Connect both services in Marketplace

Check [AKS access, ingress, DNS and TLS](existing-infrastructure.md#aks-and-network-checklist) and [prepare PostgreSQL](existing-infrastructure.md#prepare-your-own-postgresql-database). Follow the [Marketplace wizard](marketplace.md) through **PostgreSQL** using the database application login. On **Redis**, keep **Standard (PostgreSQL + Redis)**.

| Redis field | What to enter |
| --- | --- |
| **Hostname** | Only the DNS name you tested. Keep the port and connection options out of this field. |
| **Port** | Your instance's TLS port. The wizard defaults to `10000` for Azure Managed Redis. |
| **Access key or password** | The Redis credential that returned `PONG`. Enter just the key or password. |
| **Use TLS** | Leave enabled. |
| **Allow administrative Redis commands** (1.0.5 wizard) | Leave unchecked unless the [readiness check](#redis-cluster-readiness) needs `CLUSTER INFO` and your Redis service permits it. |

On **Review + create**, check the **Standard** tier, Redis hostname and port. After installation, [verify API and ELS health and an SDK flag update](operations.md#verify-the-installation).

## Redis Cluster readiness

If `/health/liveness` returns 200 but `/health/readiness` returns 503, check the API and Evaluation Server (ELS) logs. When FeatBit detects a Redis cluster, readiness uses `CLUSTER INFO`. A single hostname can still lead to a cluster. Non-clustered Redis uses `PING` and normally needs no change.

If the logs say `This operation is not available unless admin mode is enabled: CLUSTER`, confirm that your Redis provider and credentials permit `CLUSTER INFO`. In the 1.0.5 wizard, select **Redis → Standard → Allow administrative Redis commands**. This adds `,allowAdmin=true` to the API and ELS connection strings. The [Redis client option](https://github.com/StackExchange/StackExchange.Redis/blob/main/docs/Configuration.md#configuration-options) also enables other administrative commands. It grants no server permissions and cannot fix `NOPERM`, `NOAUTH` or a blocked command. Keep the password in the password field.

### Change an existing Standard installation

The 1.0.4 bundle does not read `externalRedis.allowAdmin`. Use the following procedure only with a bundle that supports it (starting with 1.0.5). In PowerShell, identify the installed extension and check its version first.

```powershell
$target = @(
    '--subscription', (Read-Host 'Subscription ID'),
    '--resource-group', (Read-Host 'AKS resource group'),
    '--cluster-type', 'managedClusters',
    '--cluster-name', (Read-Host 'AKS cluster name'),
    '--name', (Read-Host 'Extension name, usually featbit')
)
az k8s-extension show @target --query '{id:id,version:currentVersion,state:provisioningState}' -o table
```

Once you confirm the target, update just the nonsecret option. This restarts API and ELS pods. Leave [protected settings](https://learn.microsoft.com/azure/aks/deploy-extensions-az-cli) untouched. Supplying an incomplete set of protected settings can remove existing credentials.

```powershell
az k8s-extension update @target --configuration-settings externalRedis.allowAdmin=true --output none
```

Wait for the extension to reach **Succeeded** and for the new pods to become ready. [Verify both health endpoints](operations.md#verify-the-installation) on API and ELS. To remove the option, repeat the update with `externalRedis.allowAdmin=false` and verify again. Direct edits to Kubernetes Deployments can be overwritten during reconciliation or upgrades.
