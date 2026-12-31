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
| **Hostname** | The DNS name you tested, without a scheme or port |
| **Port** | Your instance's TLS port. The wizard defaults to `10000` for Azure Managed Redis. |
| **Access key or password** | The Redis credential that returned `PONG`. Enter just the key or password. |
| **Use TLS** | Leave enabled. |

On **Review + create**, check the **Standard** tier, Redis hostname and port. After installation, [verify API and ELS health and an SDK flag update](operations.md#verify-the-installation).
