#requires -Version 7.3
<#
.SYNOPSIS
Configures internal ingress on the test AKS cluster from this Terraform state.
Initializes a fresh PostgreSQL server by default. Never installs FeatBit.
.PARAMETER SkipDatabase
Refresh only the cluster credentials and ingress. Use this on an already initialized server.
.PARAMETER FeatBitRepo
Optional path to a local Git repository with the original 6.1.5 tag for offline SQL loading.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Initialize')]
param(
    [Parameter(ParameterSetName = 'Initialize')] [ValidateNotNullOrEmpty()] [string] $FeatBitRepo,
    [Parameter(ParameterSetName = 'IngressOnly')] [switch] $SkipDatabase
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$tf = "-chdir=$PSScriptRoot"
$e = terraform $tf output -json environment | ConvertFrom-Json
if ($e.resource_group -notmatch '^rg-featbit-marketplace-test(-[a-z0-9]{1,12})?$' -or
    $e.cluster_name -notmatch '^aks-fbmp-[0-9a-f]{10}$' -or
    $e.cluster_id -ne "/subscriptions/$($e.subscription_id)/resourceGroups/$($e.resource_group)/providers/Microsoft.ContainerService/managedClusters/$($e.cluster_name)") {
    throw 'Expected the disposable cluster ID from this example. Check the Terraform directory and workspace.'
}
$localDir = Join-Path $PSScriptRoot '.local'
$kubeconfig = Join-Path $localDir "$($e.cluster_name).yaml"
$action = 'Get isolated credentials and install the internal Traefik ingress controller'
if (!$SkipDatabase) {
    $action += " and verify the FeatBit 6.1.5 scripts and initialize $($e.postgres_host)"
}
if (!$PSCmdlet.ShouldProcess($e.cluster_id, $action)) { return }
if ($FeatBitRepo) { $FeatBitRepo = (Resolve-Path -LiteralPath $FeatBitRepo).ProviderPath }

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
kubectl @k apply -f (Join-Path $PSScriptRoot 'ingress-class.yaml')

# Use isolated Helm repository settings even when the operator has other charts cached.
$cache = Join-Path $localDir 'helm-cache'
New-Item -ItemType Directory -Force -Path $cache | Out-Null
helm upgrade --install traefik traefik --repo https://traefik.github.io/charts --version 43.0.0 --kubeconfig $kubeconfig --kube-context $context --repository-cache $cache --repository-config (Join-Path $localDir 'helm-repositories.yaml') --namespace traefik --create-namespace --values (Join-Path $PSScriptRoot 'traefik.yaml') --atomic --timeout 10m
$ips = kubectl @k -n traefik get service traefik -o 'jsonpath={.status.loadBalancer.ingress[*].ip}'
if ($ips -ne $e.ingress_ip) { throw "Expected an internal load balancer at $($e.ingress_ip). Check the Service and Azure permissions." }

if (!$SkipDatabase) {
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
