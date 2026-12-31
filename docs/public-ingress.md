# Publish selected services

[Deployment guide](../README.md) · [Support](../README.md#get-support)

Use `ingress_mode = "public_els"` to let internet clients receive flag changes and send events while the UI and management API remain internal. All three original routes stay private. A separate Azure Load Balancer frontend and Traefik controller serve the selected hostnames over HTTPS and WSS on port 443.

This guide uses the Terraform example. If you already manage your infrastructure, follow the [ELS Ingress example](existing-infrastructure.md#publish-only-the-evaluation-server). If you chose `private`, skip publication.

## Prepare the public IP

1. Set [the mode and three hostnames](terraform.md#choose-ingress-access) in `terraform.tfvars`. For a first publication, leave `manage_azure_dns_records = false`. Use the same state and workspace for an existing Terraform installation. [Review and apply the plan](terraform.md#2-review-and-provision).
2. [Install FeatBit](marketplace.md) on the internal class `nginx` with HTTPS. If already installed, keep the extension. [Verify all three private routes](operations.md#verify-the-installation) and check the certificates.
3. Replace default credentials. Both `public_api_els` and `public_all` expose the management API. Check authentication and authorization before choosing either. Keep privileged tokens on trusted backends.

## Publish the routes

From `terraform-src/`, review the target and publish only when ready. The public IP can serve requests as soon as the routes are active, even before DNS changes.

```powershell
terraform output public_ingress
.\Prepare-Cluster.ps1 -PublishIngress -WhatIf
.\Prepare-Cluster.ps1 -PublishIngress
$e = terraform output -json environment | ConvertFrom-Json
$k = @('--kubeconfig', (Join-Path $PWD ".local/$($e.cluster_name).yaml"), '--context', $e.cluster_name)
kubectl @k -n traefik-public get service traefik-public
kubectl @k -n featbit get ingress
```

This step skips database initialization. It installs or updates [Traefik 43.0.0](../terraform-src/traefik-public.yaml) as the separate `traefik-public` Helm release in namespace `traefik-public`. Its `featbit-public` class handles only the selected hostnames. Expect three `nginx` Ingresses plus one public Ingress for `public_els`, two for `public_api_els` or three for `public_all`. The public routes use the existing FeatBit Services and TLS Secrets. The [public controller's permissions](../terraform-src/traefik-public-rbac.yaml) allow it to read Secrets in the `featbit` namespace, including non-TLS Secrets there. Its cluster-wide access is limited to reading nodes and IngressClasses.

## Check public access

Stop local tunnels and remove hosts file overrides. From outside the VNet, test all three names against the public IP before adding DNS. Run the following in PowerShell on Windows from the same Terraform workspace. Each request sends the intended TLS server name and HTTP host. The test allows a default certificate only on anonymous requests that should be rejected.

```powershell
$pub = terraform output -json public_ingress | ConvertFrom-Json
$m = terraform output -json marketplace | ConvertFrom-Json
if (!$pub.public_ip -or $pub.ingress_mode -notin 'public_els','public_api_els','public_all') {
    throw 'Check the Terraform workspace and public ingress mode.'
}
$checks = @(
    @{ host = $m.eval_host; path = '/health/liveness'; allowed = $true }
    @{ host = $m.api_host; path = '/health/liveness'; allowed = $pub.ingress_mode -ne 'public_els' }
    @{ host = $m.ui_host; path = '/'; allowed = $pub.ingress_mode -eq 'public_all' }
)
foreach ($check in $checks) {
    $name = $check.host
    $expected = if ($check.allowed) { '200' } else { '404' }
    $options = @('--resolve', "${name}:443:$($pub.public_ip)")
    if (!$check.allowed) { $options += '--insecure' }
    $code = curl.exe -q --noproxy '*' --silent --show-error --max-time 15 @options `
        --output NUL --write-out '%{http_code}' "https://$name$($check.path)"
    if ($LASTEXITCODE -ne 0 -or $code -ne $expected) {
        throw "$name returned $code, expected $expected"
    }
    "$name $code"
}
```

For `public_els`, expect ELS **200** with a valid certificate and Traefik **404** for both the API and UI. A sign-in page, redirect or authentication challenge on a private host indicates unintended exposure. Check the Ingress list for wildcard or stale routes. Verify private access separately with normal certificate validation.

## Create public DNS records

Check that the public Service IP matches `public_ip`. Run the [external checks](#check-public-access) with `--resolve` first. Review `terraform output public_ingress` and check for existing records in the authoritative public zone. Choose one owner for each record. **Never overwrite an existing record.** If the names are in use, choose unused names or keep DNS under its existing owner.

* To **manage DNS manually**, keep `manage_azure_dns_records = false`. At any DNS provider, create one A record per entry in `dns_a_records`, all pointing to the same public IP. For direct access with Cloudflare DNS, choose **DNS only**.
* To **use Azure DNS via Terraform**, set [`azure_dns_zone`](dns-and-tls.md#azure-dns-and-tls-options) and change `manage_azure_dns_records` to `true` in `terraform.tfvars`. Run `terraform plan '-out=records.tfplan'`. Expect one public A record in `public_els`, two in `public_api_els` or three in `public_all`. Check the zone, record names and IP. Apply the reviewed plan with `terraform apply records.tfplan`.

Leave the private zones unchanged. From outside the VNet, verify that each published name resolves to `public_ip` and repeat the checks using normal DNS. Confirm that private hosts have no public address, including through wildcard records.

Test an external SDK over HTTPS and WSS. Send an event, keep the stream open through an idle period, change a flag and check the live update and reconnection. If the API is public, verify both authenticated access and rejection of unauthorized requests to protected endpoints.

## Change or remove public access

**Changing Terraform alone leaves the Helm routes in place.** To switch between public modes, keep the existing hostnames and IP. Review and apply the new mode, rerun `.\Prepare-Cluster.ps1 -PublishIngress` and repeat the [three public IP checks](#check-public-access). A failed Helm update can roll back to the previous public routes. Removing DNS alone cannot block direct requests to the IP.

- **Restrict access to ELS** by switching to `public_els`. Expect Terraform to remove the managed API record and any managed UI record. Remove the corresponding manual records at their provider. Retain the ELS record. Confirm only `featbit-public-els` remains on class `featbit-public`.
- **Add public access** by choosing [the desired mode](../README.md#choose-who-can-connect). Confirm the new names are unused. Terraform-managed records can appear before routes are ready. For manual DNS, add records after verifying the routes.

To return to `private` or destroy the environment, first remove public records. For Terraform-managed records, set `manage_azure_dns_records = false` while keeping the current public mode and zone. Review and apply the plan to delete only the records created by this stack. Remove manually managed records at their provider. Allow for DNS caching. If you installed the public controller, uninstall its release **before releasing the IP**.

```powershell
$e = terraform output -json environment | ConvertFrom-Json
$cfg = Join-Path $PWD ".local/$($e.cluster_name).yaml"
helm uninstall traefik-public --kubeconfig $cfg --kube-context $e.cluster_name --namespace traefik-public --wait
az network public-ip show --subscription $e.subscription_id -g $e.public_ip_resource_group `
  -n $e.public_ip_name --query '{ip:ipAddress,attachedTo:ipConfiguration.id}' -o json
```

Repeat the IP lookup until `attachedTo` is null. Then set `ingress_mode = "private"` and review and apply the plan to release the IP, or [clean up the test environment](terraform.md#clean-up-the-disposable-environment). Keep `enable_azure_dns_tls` and the zone configured if the private routes still use these certificates.
