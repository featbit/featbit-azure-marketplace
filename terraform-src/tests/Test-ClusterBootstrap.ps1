#requires -Version 7.3
# Exercise the real scripts with fake commands in a disposable directory.
# -Online also checks the public release against the original combined SQL digest.
[CmdletBinding()]
param([switch] $Online, [string] $TraefikChart)
if ($TraefikChart) {
    $chartPath = (Resolve-Path -LiteralPath $TraefikChart).ProviderPath
    $helmExe = (Get-Command helm -CommandType Application | Select-Object -First 1).Source
}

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
function Expect-Failure([string] $Pattern, [switch] $Publish) {
    $trace.Clear()
    try {
        if ($Publish) { & $prepare -PublishIngress -Confirm:$false }
        else { & $prepare -Confirm:$false }
    }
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
        public_ingress { '{}' }
        default { throw 'Unexpected Terraform command' }
    }
}
function az {
    $trace.Add('az')
    if ($args[0] -eq 'network' -and $args[1] -eq 'public-ip') { return $fixture.address }
    switch ($args[1]) {
        show {
            if ($args[0] -eq 'account') { return (@{ id = $target.subscription_id; tenantId = $target.tenant_id } | ConvertTo-Json) }
            @{ id = $target.cluster_id; nodeResourceGroup = 'nodes'; tags = @{ purpose = 'featbit-marketplace-test' } } | ConvertTo-Json
        }
        get-credentials { [IO.File]::WriteAllText($args[($args.IndexOf('--file') + 1)], 'test') }
        default { throw 'Unexpected Azure command' }
    }
}
function helm {
    if ($args[2] -eq 'traefik') { $trace.Add('helm'); return }
    Assert-True ($args[2] -eq 'traefik-public' -and $args[3] -eq 'traefik' -and
        $args -contains '--reset-values' -and $args -contains '--skip-crds' -and
        $args[($args.IndexOf('--namespace') + 1)] -eq 'traefik-public') 'Wrong public release settings'
    $trace.Add('public-helm')
    $json = @($input)[0]
    $fixture.values = $json | ConvertFrom-Json
    if ($TraefikChart) {
        # Only render the supplied local chart. No install or Kubernetes connection.
        $yaml = $args[($args.IndexOf('--values') + 1)]
        $render = $json | & $helmExe template traefik-public $chartPath --namespace traefik-public --kube-version 1.33.0 -f $yaml -f -
        Assert-True ($LASTEXITCODE -eq 0) 'Offline Helm template failed'
        $fixture.render = $render -join "`n"
    }
}
function Read-Host {
    $trace.Add('prompt')
    ConvertTo-SecureString 'fake-app' -AsPlainText -Force
}
function kubectl {
    $global:LASTEXITCODE = 0
    if ($args -contains 'current-context') { return $target.cluster_name }
    if ($args -contains 'ingress') { return (@{items=$fixture.routes} | ConvertTo-Json -Depth 16) }
    if ($args -contains 'secret') { return $fixture.secretType }
    if ($args -contains 'service') {
        if ($args -contains 'traefik-public') { return $fixture.serviceIp }
        return $target.ingress_ip
    }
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
    foreach ($file in 'Prepare-Cluster.ps1', 'Initialize-Database.ps1', 'Get-FeatBitSchema.ps1', 'New-PublicIngressValues.ps1', 'traefik-public.yaml', 'traefik-public-rbac.yaml') {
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
    # Older state has no postgres_managed flag. New state must explicitly distinguish
    # a server created by this stack from one supplied by the customer.
    $target.postgres_managed = $true
    $fixture.mode = 'corrupt'
    Expect-Failure '*SHA-256 mismatch*v0.0.0.sql*'
    Assert-True (!($trace -match 'create|exec')) 'Invalid SQL reached PostgreSQL'
    $target.postgres_managed = 'false'
    Expect-Failure '*postgres_managed*'
    Assert-True (($trace -join ',') -eq 'tf-environment') 'Malformed database ownership reached infrastructure'
    $target.postgres_managed = $false
    foreach ($options in @{}, @{ SkipDatabase = $true }, @{ FeatBitRepo = (Join-Path $work 'missing-repo') }) {
        $trace.Clear()
        & $prepare @options -Confirm:$false
        Assert-True (($trace -contains 'helm') -and ($trace -contains 'tf-marketplace')) 'Existing PostgreSQL skipped private ingress or Marketplace output'
        Assert-True (!($trace -match 'prompt|download|bootstrap_password|create|exec')) 'Existing PostgreSQL triggered database bootstrap'
    }

    # Old and private states must never publish. Public setup is separate from SQL and private ingress.
    Expect-Failure '*requires an applied*' -Publish
    $target.ingress_mode = 'private'
    Expect-Failure '*requires an applied*' -Publish
    $target.public_ip = $fixture.address = $fixture.serviceIp = '203.0.113.10'
    $target.public_ip_resource_group = 'nodes'
    $target.public_ip_name = 'pip-traefik-test'
    $target.public_hosts = @{api='api.example.com'; eval='els.example.com'; ui='ui.example.com'}
    $target.ingress_mode = 'public_all'
    $fixture.secretType = 'kubernetes.io/tls'
    $fixture.routes = foreach ($part in 'api','els','ui') {
        $dns = "$part.example.com"
        @{
            metadata = @{name="featbit-$part-ingress"; annotations=@{ignore='never-copy'}}
            spec = @{
                ingressClassName = 'nginx'
                tls = @(@{hosts=@($dns);secretName="custom-$part-tls"})
                rules = @(@{host=$dns;http=@{paths=@(@{
                    path='/';backend=@{service=@{name="featbit-$part";port=@{number=80}}}
                })}})
            }
        }
    }

    $trace.Clear()
    & $prepare -PublishIngress -WhatIf
    Assert-True (($trace -join ',') -eq 'tf-environment') 'Public WhatIf contacted infrastructure'
    & $prepare -SkipDatabase -Confirm:$false
    Assert-True ($trace -notcontains 'public-helm') 'Private preparation published routes'

    # Narrow the same public release twice. Each render must drop excluded routes.
    foreach ($mode in 'public_all','public_api_els','public_els') {
        $trace.Clear()
        $target.ingress_mode = $mode
        if ($mode -eq 'public_api_els') { $target.public_hosts.Remove('ui') }
        if ($mode -eq 'public_els') { $target.public_hosts.Remove('api') }
        & $prepare -PublishIngress -Confirm:$false
        Assert-True (($trace -contains 'public-helm') -and !($trace -match '^(helm|prompt|download|tf-bootstrap_password|create|exec)$')) 'Publish touched private ingress or SQL'
        $ann = $fixture.values.service.annotations
        Assert-True ($ann.'service.beta.kubernetes.io/azure-pip-name' -eq 'pip-traefik-test' -and
            $ann.'service.beta.kubernetes.io/azure-load-balancer-resource-group' -eq 'nodes') 'Wrong Azure IP binding'
        $routes = @($fixture.values.extraObjects | Where-Object { $_.kind -eq 'Ingress' })
        Assert-True ($routes.Count -eq $target.public_hosts.Count) 'Wrong number of public routes'
        foreach ($dns in $target.public_hosts.Values) {
            $part = $dns.Split('.')[0]
            $route = @($routes | Where-Object { $_.spec.rules[0].host -eq $dns })
            Assert-True ($route.Count -eq 1 -and $route[0].metadata.namespace -eq 'featbit' -and
                $route[0].metadata.labels.'featbit.co/exposure' -eq 'public' -and
                $route[0].spec.ingressClassName -eq 'featbit-public' -and
                $route[0].spec.tls[0].secretName -eq "custom-$part-tls" -and
                $route[0].spec.rules[0].http.paths[0].backend.service.name -eq "featbit-$part") "Bad route for $dns"
        }
        if ($TraefikChart) {
            $render = $fixture.render
            $objects = ($render -replace '(?m)^\s*#.*$', '') -split '(?m)^---'
            $clusterRoles = @($objects | Where-Object { $_ -match '(?m)^kind: ClusterRole\s*$' })
            $roles = @($objects | Where-Object { $_ -match '(?m)^kind: Role\s*$' })
            Assert-True ($clusterRoles.Count -eq 1 -and $clusterRoles[0] -notmatch 'secrets' -and
                $clusterRoles[0] -match 'ingressclasses' -and $roles.Count -eq 1 -and
                $roles[0] -match '(?m)^  namespace: featbit\s*$' -and $roles[0] -match 'secrets') 'Unexpected public RBAC scope'
            Assert-True ($render.Contains('--providers.kubernetesingress.ingressClass=featbit-public') -and
                $render.Contains('--providers.kubernetesingress.namespaces=featbit') -and
                $render.Contains('--providers.kubernetesingress.ingressendpoint.ip=203.0.113.10') -and
                !$render.Contains('ingressendpoint.publishedservice=') -and
                $render.Contains('--providers.kubernetesingress.labelSelector=featbit.co/exposure=public') -and
                $render -notmatch '--providers.kubernetes(crd|ingressnginx|gateway)|never-copy|azure-load-balancer-internal' -and
                $render -match 'ingressclass.kubernetes.io/is-default-class: "false"' -and
                $render -match 'type: LoadBalancer' -and $render -match '- port: 443' -and
                $render -notmatch '- port: 80\b' -and $render.Contains('pip-traefik-test') -and
                [regex]::Matches($render, '(?m)^kind: Ingress$').Count -eq $routes.Count -and
                $render.Contains('els.example.com') -and $render.Contains('custom-els-tls') -and
                $render.Contains('api.example.com') -eq ($mode -ne 'public_els') -and
                $render.Contains('ui.example.com') -eq ($mode -eq 'public_all')) 'Rendered public listener leaked a route or was misconfigured'
        }
    }

    $target.public_hosts.api = 'api.example.com'
    Expect-Failure '*public_hosts*' -Publish
    Assert-True (($trace -join ',') -eq 'tf-environment') 'Stale public API entry reached infrastructure in ELS-only mode'
    $target.public_hosts.Remove('api')
    $elsRule = $fixture.routes[1].spec.rules[0]
    $elsRule.host = 'api.example.com'
    Expect-Failure '*Unexpected host*' -Publish
    Assert-True ($trace -notcontains 'public-helm') 'Host mismatch reached Helm'
    $elsRule.host = 'els.example.com'
    $elsRule.http.paths[0].backend.service.name = 'featbit-api'
    Expect-Failure '*Unexpected host*' -Publish
    Assert-True ($trace -notcontains 'public-helm') 'An API backend on the ELS route reached Helm'
    $elsRule.http.paths[0].backend.service.name = 'featbit-els'
    $fixture.secretType = 'Opaque'
    Expect-Failure '*kubernetes.io/tls*' -Publish
    Assert-True ($trace -notcontains 'public-helm') 'Invalid TLS type reached Helm'
    $fixture.secretType = 'kubernetes.io/tls'
    $fixture.serviceIp = '203.0.113.11'
    Expect-Failure '*Expected the public load balancer*' -Publish
    $fixture.address = '203.0.113.11'
    Expect-Failure '*Reserved public IP*' -Publish
    Assert-True ($trace -notcontains 'public-helm') 'Public IP mismatch reached Helm'

    if ($Online) {
        $target.postgres_managed = $true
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
