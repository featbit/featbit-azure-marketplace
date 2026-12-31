# DNS and TLS certificates

[Deployment guide](../README.md) · [Support](../README.md#get-support)

These steps cover the [Terraform test environment](terraform.md). On your own cluster, arrange renewal with your existing issuer and supply the matching Secrets in the [Marketplace wizard](marketplace.md).

| Choose one certificate source | Before `terraform plan` | After cluster preparation |
| --- | --- | --- |
| Your own certificates | Leave both TLS automation options off | [Create TLS Secrets](#bring-your-own-tls-certificates) |
| Azure DNS | [Set the zone and enable Azure DNS TLS](#azure-dns-and-tls-options) | [Request certificates](#issue-certificates-with-azure-dns) |
| Cloudflare | [Set hostnames and enable Cloudflare TLS](#optional-https-with-cloudflare-dns-01) | [Configure cert-manager and request certificates](#issue-certificates-with-cloudflare) |

Certificates cover all three hosts, even for `public_els`. Only the ELS address is public in that mode. Publicly trusted certificates disclose names in Certificate Transparency logs. For confidential hostnames, use an internal CA.

## Azure DNS and TLS options

Azure Private DNS always resolves the three custom hostnames to `10.82.0.240` inside the VNet. For public DNS, you can configure either or both of these independent options in `terraform.tfvars`.

| Setting | Default | When enabled |
| --- | --- | --- |
| `enable_azure_dns_tls` | `false` | Prepare AKS for [DNS-01 issuance](#issue-certificates-with-azure-dns) and renewal of all three certificates, even in private mode. |
| `manage_azure_dns_records` | `false` | Terraform manages public A records for the selected public hosts. Enable only [after testing the public routes](public-ingress.md#create-public-dns-records). |

For either option, use an existing, delegated **public** Azure DNS zone in the same subscription, outside the disposable resource groups. For Azure DNS TLS, the zone must be authoritative for all three hostnames and their `_acme-challenge` TXT records. Check for delegated child zones and CNAMEs that send validation elsewhere. For A records alone, only the published names must belong to it. A [dedicated subdomain](https://learn.microsoft.com/azure/dns/delegate-subdomain) limits the scope of DNS permissions. For the [example hostnames](terraform.md#choose-ingress-access), edit these settings before provisioning.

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

## Optional HTTPS with Cloudflare DNS-01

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

With this option on, Terraform outputs a [cert-manager manifest](../terraform-src/cloudflare-tls.tf). Complete [the Cloudflare certificate step](#issue-certificates-with-cloudflare) after preparing AKS. Let's Encrypt validates temporary public TXT records through [DNS-01](https://letsencrypt.org/docs/challenge-types/#dns-01-challenge) and publishes the certificate names in [Certificate Transparency logs](https://letsencrypt.org/docs/ct-logs/).

## After provisioning

Run the following options from `terraform-src/` after [preparing the cluster and setting up the dedicated kubeconfig](terraform.md#verify-ingress-and-redis). Complete only your chosen option, then [continue to Marketplace](marketplace.md).

## Issue certificates with Azure DNS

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

## Bring your own TLS certificates

Skip this section if a certificate manager already supplies the Secrets. For a fresh installation, use [the `$k` arguments from cluster preparation](terraform.md#verify-ingress-and-redis) and PEM files in a protected directory outside the checkout. Supply the certificate chain and matching private key for each hostname.

```powershell
$certDir = Read-Host 'Directory containing ui, api and els PEM pairs'
kubectl @k create namespace featbit --dry-run=client -o yaml | kubectl @k apply -f -
foreach ($service in 'ui', 'api', 'els') {
    kubectl @k -n featbit create secret tls "featbit-$service-tls" `
      --cert "$certDir/$service.crt" --key "$certDir/$service.key"
}
```

For example, `api.crt` must cover the API hostname. Arrange renewal before expiry. Keep private keys out of Git and Terraform.

## Issue certificates with Cloudflare

Run this section only for `enable_cloudflare_tls = true`. Use the same PowerShell session and isolated kubeconfig from cluster preparation. On this fresh test cluster, install [cert-manager](https://cert-manager.io/docs/installation/helm/) once. The public resolvers let its [DNS self-check](https://cert-manager.io/docs/configuration/acme/dns01/) see the validation records outside the private zones. Allow outbound DNS to these resolvers and HTTPS to Cloudflare and Let's Encrypt.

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
