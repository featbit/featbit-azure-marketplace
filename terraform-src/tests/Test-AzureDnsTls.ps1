#requires -Version 7.3
# Exercise the opt-in Azure DNS setup against fake tools in an isolated directory.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$work = [IO.Directory]::CreateTempSubdirectory('featbit-tls-test-').FullName
$prepare = Join-Path $work 'Prepare-Cluster.ps1'
$target = @{
    subscription_id = 'test-sub'
    tenant_id = 'test-tenant'
    resource_group = 'rg-featbit-marketplace-test'
    cluster_name = 'aks-fbmp-1234567890'
    cluster_id = '/subscriptions/test-sub/resourceGroups/rg-featbit-marketplace-test/providers/Microsoft.ContainerService/managedClusters/aks-fbmp-1234567890'
}
$trace = [Collections.Generic.List[string]]::new()
$fixture = @{ mode = 'fresh' }
$labels = @{ 'featbit.co/managed-by' = 'azure-dns-tls' }
$issuer = 'featbit-azure-letsencrypt'
$tls = @{
    helm_values = @{ podLabels = @{ 'azure.workload.identity/use' = 'true' } }
    issuer = @{
        kind = 'ClusterIssuer'
        metadata = @{ name = $issuer; labels = $labels }
        spec = @{ acme = @{
            privateKeySecretRef = @{ name = 'featbit-azure-acme-account' }
            solvers = @(@{
                selector = @{ dnsNames = @('ui.example.com', 'api.example.com', 'els.example.com') }
                dns01 = @{ azureDNS = @{ subscriptionID = $target.subscription_id } }
            })
        } }
    }
    certificates = @('api', 'els', 'ui' | ForEach-Object {
        @{ metadata = @{ name = "featbit-$_-tls"; labels = $labels }
           spec = @{ secretName = "featbit-$_-tls"; issuerRef = @{ name = $issuer; kind = 'ClusterIssuer' } } }
    })
}

function Assert-True([bool] $Condition, [string] $Message) {
    if (!$Condition) { throw $Message }
}
function Expect-Blocked([string] $Mode, [string] $Message) {
    $fixture.mode = $Mode
    $trace.Clear()
    try { & $prepare -ConfigureAzureTls -Confirm:$false }
    catch {
        if ($_.Exception.Message -notlike $Message) { throw }
        Assert-True (!($trace -match 'helm|apply|create')) "$Mode reached a mutating command"
        return
    }
    throw "Expected $Mode to be blocked"
}

function terraform {
    $trace.Add("tf-$($args[-1])")
    switch ($args[-1]) {
        environment { $target | ConvertTo-Json }
        azure_dns_tls { $tls | ConvertTo-Json -Depth 16 }
        default { throw 'Unexpected Terraform command' }
    }
}
function az {
    $trace.Add('az')
    switch ("$($args[0]) $($args[1])") {
        'account show' { @{ id = $target.subscription_id; tenantId = $target.tenant_id } | ConvertTo-Json }
        'aks show' {
            @{ id = $target.cluster_id; tags = @{ purpose = 'featbit-marketplace-test' }
               oidcIssuerProfile = @{ enabled = $true }
               securityProfile = @{ workloadIdentity = @{ enabled = $fixture.mode -ne 'no-identity' } }
            } | ConvertTo-Json -Depth 4
        }
        'aks get-credentials' { return }
        default { throw 'Unexpected Azure command' }
    }
}
function helm {
    $trace.Add("helm-$($args[0])")
    $values = @($input)[0] | ConvertFrom-Json
    Assert-True ($args -contains 'cert-manager' -and $args -contains 'v1.22.0' -and
        $args -contains '--wait' -and $args -contains $target.cluster_name -and
        $values.podLabels.'azure.workload.identity/use' -eq 'true') 'Wrong cert-manager release or values'
}
function kubectl {
    if ($args -contains 'current-context') { return $target.cluster_name }
    Assert-True ($args -contains $target.cluster_name -and $args -contains '--kubeconfig') 'Missing isolated context'
    if ($args -contains 'get') {
        switch ($args[$args.IndexOf('get') + 1]) {
            crd { if ($fixture.mode -in 'unmanaged', 'rerun', 'foreign-issuer', 'foreign-cert', 'replaced-secret') { 'certificates.cert-manager.io' } }
            deployment {
                if ($fixture.mode -in 'rerun', 'foreign-issuer', 'foreign-cert', 'foreign-controller', 'replaced-secret') {
                    @{ metadata = @{ annotations = @{ 'meta.helm.sh/release-name' = 'cert-manager' } }
                       spec = @{ template = @{ metadata = @{ labels = if ($fixture.mode -eq 'foreign-controller') { @{} } else { $labels } } } }
                    } | ConvertTo-Json -Depth 10
                }
            }
            clusterissuer {
                if ($fixture.mode -eq 'foreign-issuer') { return '{"metadata":{}}' }
                $tls.issuer | ConvertTo-Json -Depth 16
            }
            'certificates.cert-manager.io' {
                if ($fixture.mode -eq 'foreign-cert') { return '{"items":[{"metadata":{"name":"other"},"spec":{"secretName":"featbit-ui-tls"}}]}' }
                @{ items = $tls.certificates } | ConvertTo-Json -Depth 10
            }
            secret {
                $name = $args[$args.IndexOf('secret') + 1]
                Assert-True ($args[-1] -eq 'name' -or $args[-1] -like 'jsonpath={.metadata.*') 'Unexpected Secret output'
                if ($fixture.mode -in 'foreign-tls', 'replaced-secret' -and $name -eq 'featbit-ui-tls') { return "$name/" }
                if ($fixture.mode -eq 'foreign-account' -and $name -eq 'featbit-azure-acme-account') { return "secret/$name" }
                if ($fixture.mode -eq 'rerun') { return "$name/azure-dns-tls" }
            }
            namespace { if ($fixture.mode -eq 'rerun') { 'namespace/featbit' } }
            default { throw "Unexpected kubectl get $args" }
        }
        return
    }
    if ($args -contains 'create' -and $args -contains 'namespace' -and $args -contains 'featbit') { $trace.Add('create'); return }
    if ($args -contains 'apply') {
        $manifest = @($input)[0] | ConvertFrom-Json
        $trace.Add("apply-$($manifest.kind)")
        if ($manifest.kind -eq 'List') {
            Assert-True ($manifest.items.Count -eq 3 -and $args -contains 'featbit') 'Wrong Certificate list'
        }
        return
    }
    if ($args -contains 'wait' -and $args -contains '--for=condition=Ready') {
        if ($args -contains 'clusterissuer/featbit-azure-letsencrypt') { $trace.Add('issuer-ready'); return }
        Assert-True (($args -like 'certificate/featbit-*-tls').Count -eq 3 -and $args -contains 'featbit') 'Wrong readiness targets'
        $trace.Add('certs-ready')
        return
    }
    throw "Unexpected kubectl command $args"
}

try {
    foreach ($file in 'Prepare-Cluster.ps1', 'Install-AzureDnsTls.ps1') {
        Copy-Item -LiteralPath (Join-Path $root $file) -Destination $work
    }
    & $prepare -ConfigureAzureTls:$false -Confirm:$false
    Assert-True ($trace.Count -eq 0) 'False switch must not fall through to initialization'
    Expect-Blocked 'disabled' '*enable_azure_dns_tls*'
    $target.azure_dns_tls_enabled = $true
    $trace.Clear()
    & $prepare -ConfigureAzureTls -WhatIf
    Assert-True (($trace -join ',') -eq 'tf-environment,tf-azure_dns_tls' -and
        !(Test-Path -LiteralPath (Join-Path $work '.local'))) 'WhatIf must stop before contacting Azure or creating files'
    Expect-Blocked 'no-identity' '*OIDC*'
    Expect-Blocked 'unmanaged' '*existing cert-manager installation*'
    Expect-Blocked 'foreign-controller' '*existing cert-manager controller*'
    Expect-Blocked 'foreign-account' '*ACME account Secret*'
    Expect-Blocked 'foreign-issuer' '*take over ClusterIssuer*'
    Expect-Blocked 'foreign-cert' '*existing Certificate*'
    Expect-Blocked 'foreign-tls' '*existing TLS Secret*'
    Expect-Blocked 'replaced-secret' '*existing TLS Secret*'

    foreach ($mode in 'fresh', 'rerun') {
        $fixture.mode = $mode
        $trace.Clear()
        & $prepare -ConfigureAzureTls -Confirm:$false
        $action = if ($mode -eq 'fresh') { 'helm-install,create' } else { 'helm-upgrade' }
        Assert-True (($trace -join ',') -eq "tf-environment,tf-azure_dns_tls,az,az,az,$action,apply-ClusterIssuer,issuer-ready,apply-List,certs-ready") "Unexpected $mode sequence $trace"
    }
    Write-Host 'Azure DNS TLS bootstrap tests passed.'
} finally {
    if ((Split-Path $work -Leaf) -like 'featbit-tls-test-*' -and
        (Split-Path $work -Parent) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())) {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
