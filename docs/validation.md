# Validate changes without Azure

[Deployment guide](../README.md) · [Support](../README.md#get-support)

From `terraform-src/`, run `terraform init -backend=false`, `terraform fmt -check -recursive` and `terraform validate` to check configuration. Run `terraform test` with Terraform 1.7+ to check both storage topologies, PostgreSQL ownership safeguards, optional peering, ingress modes, Azure DNS options and invalid inputs. Both providers are mocked. Two tests save a simulated resource ID in memory to check changes across plans. These tests do not check actual regional quotas, private connectivity or Marketplace deployment.

Run `.\tests\Test-AzureDnsTls.ps1` to check the Azure DNS TLS setup locally. Run `.\tests\Test-ClusterBootstrap.ps1` to simulate infrastructure and download failures and verify that the script skips database setup for [existing PostgreSQL](aks-existing-postgresql.md). Add `-Online` to verify the real SQL downloads, execution order, rejection of a modified final script and cleanup on failure. Both modes stub deployment commands and never execute SQL.

To also check the public listener, RBAC and service selection against the pinned chart, pass a local chart archive. This runs `helm template` offline for all three public modes. The example uses the chart cached during preparation. On a fresh checkout, supply the location of your own Traefik 43.0.0 archive.

```powershell
.\tests\Test-ClusterBootstrap.ps1 -TraefikChart .\.local\helm-cache\traefik-43.0.0.tgz
```
