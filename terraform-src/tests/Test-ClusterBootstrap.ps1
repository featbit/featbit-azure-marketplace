#requires -Version 7.3
# Exercise the real scripts with fake commands in a disposable directory.
# -Online also checks the public release against the original combined SQL digest.
[CmdletBinding()]
param([switch] $Online)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$work = [IO.Directory]::CreateTempSubdirectory('featbit-bootstrap-test-').FullName
$prepare = Join-Path $work 'Prepare-Cluster.ps1'
$target = @{
    subscription_id = 'test-subscription'
    tenant_id       = 'test-tenant'
    resource_group  = 'rg-featbit-marketplace-test'
    cluster_name    = 'aks-fbmp-1234567890'
    cluster_id      = '/subscriptions/test-subscription/resourceGroups/rg-featbit-marketplace-test/providers/Microsoft.ContainerService/managedClusters/aks-fbmp-1234567890'
    ingress_ip      = '10.82.0.240'
    postgres_host   = 'test.postgres.database.azure.com'
}
$trace = [Collections.Generic.List[string]]::new()
$sqlFixtureCache = @{}
$fixture = @{ mode = 'blocked' }
function Assert-True([bool] $Condition, [string] $Message) {
    if (!$Condition) { throw $Message }
}
function Expect-Failure([string] $Pattern) {
    $trace.Clear()
    try { & $prepare -Confirm:$false }
    catch {
        if ($_.Exception.Message -notlike $Pattern) { throw }
        return
    }
    throw "Expected error matching $Pattern"
}

# All external infrastructure commands are stubbed. Only the opt-in GitHub check uses the network.
function terraform {
    $trace.Add("tf-$($args[-1])")
    switch ($args[-1]) {
        environment { $target | ConvertTo-Json }
        bootstrap_password { 'fake-admin' }
        marketplace { '{}' }
        default { throw 'Unexpected Terraform command' }
    }
}
function az {
    $trace.Add('az')
    switch ($args[1]) {
        show {
            if ($args[0] -eq 'account') { return (@{ id = $target.subscription_id; tenantId = $target.tenant_id } | ConvertTo-Json) }
            @{ id = $target.cluster_id; tags = @{ purpose = 'featbit-marketplace-test' } } | ConvertTo-Json
        }
        get-credentials { [IO.File]::WriteAllText($args[($args.IndexOf('--file') + 1)], 'test') }
        default { throw 'Unexpected Azure command' }
    }
}
function helm { $trace.Add('helm') }
function Read-Host {
    $trace.Add('prompt')
    ConvertTo-SecureString 'fake-app' -AsPlainText -Force
}
function kubectl {
    $global:LASTEXITCODE = 0
    if ($args -contains 'current-context') { return $target.cluster_name }
    if ($args -contains 'service') { return $target.ingress_ip }
    if ($args -contains 'namespace') {
        if ($args -contains 'create') { $trace.Add('create') }
        if ($args -contains 'delete') { $trace.Add('delete') }
    }
    if ($args -contains 'exec') {
        $trace.Add('exec')
        $payload = @($input)[0]
        $sql = ($payload -split "`n", 3)[2]
        $sql = $sql.Substring(0, $sql.Length - 1)
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($sql)))
        Assert-True ($hash -eq '6256CB55BB9CE4C755FAAF51EA4ED178442E163A46E6863EAD2543239050D78F') 'SQL bytes or order changed'
        if ($fixture.mode -eq 'exists') { return 'already-exists' }
        return 'ready'
    }
}
function Invoke-WebRequest {
    param($Uri, $TimeoutSec, $MaximumRedirection, $ErrorAction)
    $trace.Add('download')
    if ($fixture.mode -eq 'blocked') { throw 'Simulated network failure' }
    if ($fixture.mode -eq 'corrupt') { return @{RawContentStream = [IO.MemoryStream]::new([byte[]](1, 2))} }
    $base = 'https://raw.githubusercontent.com/featbit/featbit/d2c8fc559268122c71611137a357f3465beac548/infra/postgresql/docker-entrypoint-initdb.d/'
    Assert-True ($Online -and $Uri.StartsWith($base) -and $Uri.Substring($base.Length) -cmatch '^v\d+\.\d+\.\d+\.sql$') 'Unexpected download'
    if (!$sqlFixtureCache.ContainsKey($Uri)) {
        $r = Microsoft.PowerShell.Utility\Invoke-WebRequest -Uri $Uri -TimeoutSec 30 -MaximumRedirection 0
        try { $sqlFixtureCache[$Uri] = $r.RawContentStream.ToArray() } finally { $r.RawContentStream.Dispose() }
    }
    $bytes = $sqlFixtureCache[$Uri]
    if ($fixture.mode -eq 'corrupt-last' -and $Uri.EndsWith('/v6.1.0.sql')) { $bytes = [byte[]](1, 2) }
    return @{RawContentStream = [IO.MemoryStream]::new($bytes)}
}

try {
    foreach ($file in 'Prepare-Cluster.ps1', 'Initialize-Database.ps1', 'Get-FeatBitSchema.ps1') {
        Copy-Item -LiteralPath (Join-Path $root $file) -Destination $work
    }
    & $prepare -WhatIf
    Assert-True (($trace -join ',') -eq 'tf-environment') 'WhatIf must stop after reading the target'
    Assert-True (!(Test-Path -LiteralPath (Join-Path $work '.local'))) 'WhatIf created local files'
    $trace.Clear()
    & $prepare -SkipDatabase -Confirm:$false
    Assert-True (($trace -contains 'helm') -and !($trace -match 'prompt|download|bootstrap_password|create|exec')) 'Ingress-only mode touched the database'
    Expect-Failure '*Could not download*v0.0.0.sql*'
    Assert-True (!($trace -match 'create|exec')) 'Network failure reached PostgreSQL'
    $fixture.mode = 'corrupt'
    Expect-Failure '*SHA-256 mismatch*v0.0.0.sql*'
    Assert-True (!($trace -match 'create|exec')) 'Invalid SQL reached PostgreSQL'

    if ($Online) {
        $fixture.mode = 'success'
        $trace.Clear()
        & $prepare -Confirm:$false
        Assert-True ($sqlFixtureCache.Count -eq 12 -and $trace[-2] -eq 'delete' -and $trace[-3] -eq 'exec') 'Incomplete bootstrap or cleanup'
        $fixture.mode = 'corrupt-last'
        Expect-Failure '*SHA-256 mismatch*v6.1.0.sql*'
        Assert-True (!($trace -match 'create|exec')) 'A partial schema reached PostgreSQL'
        $fixture.mode = 'exists'
        Expect-Failure '*Refusing to overwrite*'
        Assert-True ($trace[-1] -eq 'delete') 'Expected namespace cleanup on failure'
    }
    Assert-True (!(Get-ChildItem -LiteralPath $work -Recurse -Filter '*.sql')) 'Unexpected SQL files on disk'
    Write-Host 'Bootstrap checks passed.'
} finally {
    if ((Split-Path $work -Leaf) -like 'featbit-bootstrap-test-*' -and
        (Split-Path $work -Parent) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())) {
        [IO.Directory]::Delete($work, $true)
    }
}
