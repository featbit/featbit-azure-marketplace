# Use existing AKS and PostgreSQL without Redis

[Deployment choices](../README.md#choose-your-starting-point) · [Support](../README.md#get-support)

Choose **Standalone** when PostgreSQL will handle both storage and messaging. You can still [scale each FeatBit service](scaling.md) independently.

## 1. Prepare the database and application login

- **New FeatBit database on an existing server** — Follow the [schema setup instructions](existing-infrastructure.md#prepare-your-own-postgresql-database) before installing the extension. The first SQL script creates the database.
- **Existing FeatBit database** — Back it up and check that its schema matches the target release. Skip the initial setup scripts.

Test the application login from the AKS network. It needs read and write access to the FeatBit tables. Record the server hostname, port, database name and application username. Keep the password in your secret store.

## 2. Install without Redis

1. Check [AKS access, ingress, DNS and TLS](existing-infrastructure.md#aks-and-network-checklist). Skip the Terraform setup scripts.
2. Follow the [Marketplace wizard](marketplace.md) through **PostgreSQL**. Enter the application credentials you tested. Use the server hostname with **VerifyFull** and a trusted certificate.
3. On **Redis**, change the default **Standard** to **Standalone (PostgreSQL only)**. The Redis connection fields disappear. You can continue without a Redis hostname, port or key.
4. On **Review + create**, confirm the tier is **Standalone**. After installation, [verify sign-in and an SDK flag update](operations.md#verify-the-installation).
