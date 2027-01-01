#requires -Version 7.3
<#
.SYNOPSIS
Prepares private ingress and initializes only a new Terraform-managed PostgreSQL server.
Database setup is always skipped for customer-supplied PostgreSQL.
Run -PublishIngress separately after installing FeatBit through Marketplace.
.PARAMETER SkipDatabase
Refresh only the cluster credentials and ingress. Use this on an already initialized server.
.PARAMETER ConfigureAzureTls
Set up automatic Let's Encrypt certificates via Azure DNS. Skips database and ingress setup.
.PARAMETER PublishIngress
Publish only the HTTPS hosts selected in the applied Terraform state. Skips database and private ingress setup.
.PARAMETER FeatBitRepo
Optional path to a local Git repository with the original 6.1.5 tag for offline SQL loading.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Initialize')]
param(
    [Parameter(ParameterSetName = 'Initialize')] [ValidateNotNullOrEmpty()] [string] $FeatBitRepo,
    [Parameter(ParameterSetName = 'IngressOnly')] [switch] $SkipDatabase,
    [Parameter(ParameterSetName = 'AzureTls', Mandatory)] [switch] $ConfigureAzureTls,
    [Parameter(ParameterSetName = 'Publish', Mandatory)] [switch] $PublishIngress
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if ($PSCmdlet.ParameterSetName -eq 'Publish' -and !$PublishIngress) { return }
if ($PSCmdlet.ParameterSetName -eq 'AzureTls' -and !$ConfigureAzureTls) { return }
$tf = "-chdir=$PSScriptRoot"
$e = terraform $tf output -json environment | ConvertFrom-Json
if ($e.resource_group -notmatch '^rg-featbit-marketplace-test(-[a-z0-9]{1,12})?$' -or
    $e.cluster_name -notmatch '^aks-fbmp-[0-9a-f]{10}$' -or
    $e.cluster_id -ne "/subscriptions/$($e.subscription_id)/resourceGroups/$($e.resource_group)/providers/Microsoft.ContainerService/managedClusters/$($e.cluster_name)") {
    throw 'Expected the disposable cluster ID from this example. Check the Terraform directory and workspace.'
}
# Older Terraform states always provisioned PostgreSQL. Never coerce a string such as "false" to true.
$managedPostgres = $e.postgres_managed
if (!$e.PSObject.Properties['postgres_managed']) { $managedPostgres = $true }
if ($managedPostgres -isnot [bool]) { throw 'Expected a boolean postgres_managed in the Terraform environment output.' }
$initializeDatabase = $managedPostgres -and !$SkipDatabase
$localDir = Join-Path $PSScriptRoot '.local'
$kubeconfig = Join-Path $localDir "$($e.cluster_name).yaml"
$action = 'Get isolated credentials and install the internal Traefik ingress controller'
if ($ConfigureAzureTls) {
    if (!$e.azure_dns_tls_enabled) { throw 'Azure TLS requires an applied enable_azure_dns_tls = true configuration.' }
    $tls = terraform $tf output -json azure_dns_tls | ConvertFrom-Json
    $solver = $tls.issuer.spec.acme.solvers[0]
    if ($solver.dns01.azureDNS.subscriptionID -ne $e.subscription_id -or $tls.certificates.Count -ne 3) {
        throw 'Invalid Azure DNS TLS configuration. Check the Terraform workspace.'
    }
    $names = $solver.selector.dnsNames -join ', '
    $action = "Configure cert-manager and request public Let's Encrypt certificates for $names via Azure DNS"
} elseif ($PublishIngress) {
    if (!$e.public_ip -or !$e.public_ip_name -or !$e.public_ip_resource_group) {
        throw 'Public ingress requires an applied Terraform configuration with a reserved public IP.'
    }
    $publicValues = Join-Path $PSScriptRoot 'New-PublicIngressValues.ps1'
    $hostsToPublish = (& $publicValues -Environment $e -ListHosts) -join ', '
    $action = "Publish $hostsToPublish on the internet at $($e.public_ip):443 ($($e.ingress_mode))"
} elseif ($initializeDatabase) {
    $action += " and verify the FeatBit 6.1.5 scripts and initialize $($e.postgres_host)"
} elseif (!$managedPostgres) {
    Write-Host 'Skipping database setup for existing PostgreSQL. Verify the schema and application login before installing FeatBit.'
}
if (!$PSCmdlet.ShouldProcess($e.cluster_id, $action)) { return }
if ($initializeDatabase -and $FeatBitRepo) { $FeatBitRepo = (Resolve-Path -LiteralPath $FeatBitRepo).ProviderPath }

$account = az account show --subscription $e.subscription_id -o json | ConvertFrom-Json
if ($account.id -ne $e.subscription_id -or $account.tenantId -ne $e.tenant_id) {
    throw 'Your Azure CLI tenant or subscription does not match this environment.'
}
$cluster = az aks show --subscription $e.subscription_id -g $e.resource_group -n $e.cluster_name -o json | ConvertFrom-Json
if ($cluster.id -ne $e.cluster_id -or $cluster.tags.purpose -ne 'featbit-marketplace-test') {
    throw 'Refusing to configure an unrecognized cluster.'
}

New-Item -ItemType Directory -Force -Path $localDir | Out-Null
az aks get-credentials --subscription $e.subscription_id -g $e.resource_group -n $e.cluster_name --file $kubeconfig --overwrite-existing -o none
$context = kubectl --kubeconfig $kubeconfig config current-context
if ($context -ne $e.cluster_name) { throw 'Unexpected AKS context.' }
$k = @('--kubeconfig', $kubeconfig, '--context', $context)
# Use isolated Helm repository settings even when the operator has other charts cached.
$cache = Join-Path $localDir 'helm-cache'
New-Item -ItemType Directory -Force -Path $cache | Out-Null
if ($ConfigureAzureTls) {
    if (!$cluster.oidcIssuerProfile.enabled -or !$cluster.securityProfile.workloadIdentity.enabled) {
        throw 'AKS must have both OIDC and Workload Identity enabled for Azure DNS TLS.'
    }
    . (Join-Path $PSScriptRoot 'Install-AzureDnsTls.ps1')
    Install-AzureDnsTls -Config $tls -Kubeconfig $kubeconfig -Context $context -Cache $cache
    return
}

$helmOptions = @('--repo', 'https://traefik.github.io/charts', '--version', '43.0.0',
    '--kubeconfig', $kubeconfig, '--kube-context', $context, '--repository-cache', $cache,
    '--repository-config', (Join-Path $localDir 'helm-repositories.yaml'),
    '--create-namespace', '--atomic', '--timeout', '10m')

if ($PublishIngress) {
    if ($cluster.nodeResourceGroup -ne $e.public_ip_resource_group) {
        throw 'Public IP resource group does not match the AKS node resource group.'
    }
    $address = az network public-ip show --subscription $e.subscription_id -g $e.public_ip_resource_group -n $e.public_ip_name --query ipAddress -o tsv
    if ($address -ne $e.public_ip) { throw 'Reserved public IP does not match Terraform state.' }

    $existing = kubectl @k -n featbit get ingress -o json | ConvertFrom-Json
    $values = & $publicValues -Environment $e -Ingress $existing.items
    foreach ($route in $values.extraObjects) {
        $secret = $route.spec.tls[0].secretName
        $type = kubectl @k -n featbit get secret $secret -o 'jsonpath={.type}'
        if ($type -ne 'kubernetes.io/tls') { throw "Expected a kubernetes.io/tls Secret named $secret." }
    }

    # Keep the scoped permissions and selected routes in the same Helm release.
    # A successful upgrade removes any API or UI routes excluded by the new mode.
    $values.extraObjects += (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'traefik-public-rbac.yaml'))
    $values | ConvertTo-Json -Depth 16 -Compress |
        helm upgrade --install traefik-public traefik @helmOptions --namespace traefik-public --skip-crds --reset-values --values (Join-Path $PSScriptRoot 'traefik-public.yaml') --values -
    $ip = kubectl @k -n traefik-public get service traefik-public -o 'jsonpath={.status.loadBalancer.ingress[*].ip}'
    if ($ip -ne $e.public_ip) { throw "Expected the public load balancer at $($e.public_ip). Check Azure permissions and the Service." }
    terraform $tf output public_ingress
    return
}

kubectl @k apply -f (Join-Path $PSScriptRoot 'ingress-class.yaml')
helm upgrade --install traefik traefik @helmOptions --namespace traefik --values (Join-Path $PSScriptRoot 'traefik.yaml')
$ips = kubectl @k -n traefik get service traefik -o 'jsonpath={.status.loadBalancer.ingress[*].ip}'
if ($ips -ne $e.ingress_ip) { throw "Expected an internal load balancer at $($e.ingress_ip). Check the Service and Azure permissions." }

if ($initializeDatabase) {
    $admin = $app = $null
    try {
        $admin = terraform $tf output -raw bootstrap_password | ConvertTo-SecureString -AsPlainText -Force
        $app = Read-Host 'New featbitapp password from your password manager (keep it for Marketplace)' -AsSecureString
        & (Join-Path $PSScriptRoot 'Initialize-Database.ps1') -Kubeconfig $kubeconfig -PostgresHost $e.postgres_host -FeatBitRepo $FeatBitRepo -AdminPassword $admin -AppPassword $app -Confirm:$false
    } finally {
        ${admin}?.Dispose()
        ${app}?.Dispose()
    }
}
Write-Host "Isolated kubeconfig: $kubeconfig"
terraform $tf output marketplace
if ($e.public_ip) {
    Write-Host 'After installing and securing FeatBit, run .\Prepare-Cluster.ps1 -PublishIngress to reconcile the public routes.'
}
