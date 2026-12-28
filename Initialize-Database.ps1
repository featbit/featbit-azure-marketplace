#requires -Version 7.3
<#
.SYNOPSIS
Initializes a new, empty preview server through a temporary PostgreSQL client on the test AKS cluster.
.DESCRIPTION
Use a dedicated kubeconfig and pass both passwords as SecureStrings from Read-Host -AsSecureString.
This is a one-time bootstrap, not a migration. A partial failure requires manual inspection before retrying.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)] [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })] [string] $Kubeconfig,
    [Parameter(Mandatory)] [ValidatePattern('^[a-z0-9][a-z0-9-]*\.postgres\.database\.azure\.com$')] [string] $PostgresHost,
    [Parameter(Mandatory)] [string] $FeatBitRepo,
    [Parameter(Mandatory)] [securestring] $AdminPassword,
    [Parameter(Mandatory)] [securestring] $AppPassword
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandArgumentPassing = 'Standard'
$PSNativeCommandUseErrorActionPreference = $false
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$commit = 'd2c8fc559268122c71611137a357f3465beac548'
$tag = git --no-replace-objects -C $FeatBitRepo rev-parse --verify 'refs/tags/6.1.5^{commit}'
if ($LASTEXITCODE -ne 0 -or $tag -cne $commit) { throw 'Expected the original FeatBit 6.1.5 tag in -FeatBitRepo.' }
$paths = git --no-replace-objects -C $FeatBitRepo ls-tree --name-only $commit infra/postgresql/docker-entrypoint-initdb.d/
if ($LASTEXITCODE -ne 0) { throw 'Cannot list the FeatBit SQL scripts.' }
$paths = @($paths | Where-Object { $_ -like '*.sql' } |
    Sort-Object { [version]([IO.Path]::GetFileNameWithoutExtension($_).TrimStart('v')) })
if ($paths.Count -ne 12) { throw 'Expected exactly 12 SQL scripts in FeatBit 6.1.5.' }
$schema = foreach ($path in $paths) {
    $sql = git --no-replace-objects -C $FeatBitRepo cat-file blob "${commit}:$path"
    if ($LASTEXITCODE -ne 0) { throw "Cannot read $path." }
    $sql -join "`n"
}

$k = @('--kubeconfig', (Resolve-Path -LiteralPath $Kubeconfig).ProviderPath)
$context = kubectl @k config current-context
if ($LASTEXITCODE -ne 0 -or !$context) { throw 'The test kubeconfig needs a current context.' }
if (!$PSCmdlet.ShouldProcess("$PostgresHost via $context", 'Create the featbit database, demo data and featbitapp login')) { return }

$namespace = 'featbit-init-' + [guid]::NewGuid().ToString('N')
$k += @('--context', $context, '--namespace', $namespace)
$pod = @{
    apiVersion = 'v1'
    kind = 'Pod'
    metadata = @{ name = 'psql' }
    spec = @{
        automountServiceAccountToken = $false
        restartPolicy = 'Never'
        activeDeadlineSeconds = 600
        securityContext = @{ runAsNonRoot = $true; runAsUser = 70; seccompProfile = @{ type = 'RuntimeDefault' } }
        containers = @(@{
            name = 'psql'
            image = 'postgres:17-alpine'
            command = @('sleep', '600')
            securityContext = @{ allowPrivilegeEscalation = $false; capabilities = @{ drop = @('ALL') } }
        })
    }
}

# Only this fixed program and the hostname are command arguments. No TTY, so psql's
# \password reads the two matching lines from its pipe and hashes the password client-side.
$client = @'
set -eu
IFS= read -r PGPASSWORD
IFS= read -r app_password
export PGPASSWORD PGHOST="$1" PGUSER=featbitadmin PGDATABASE=postgres PGCONNECT_TIMEOUT=15
export PGSSLMODE=verify-full PGSSLROOTCERT=/etc/ssl/certs/ca-certificates.crt
test -s "$PGSSLROOTCERT"
sql() { psql -X -w -q -v ON_ERROR_STOP=1 "$@"; }
existing=$(sql -At -c "SELECT EXISTS(SELECT FROM pg_database WHERE datname='featbit') OR EXISTS(SELECT FROM pg_roles WHERE rolname='featbitapp')")
if [ "$existing" != f ]; then echo already-exists; exit 1; fi
echo schema
sql -f -
echo permissions
export PGDATABASE=featbit
sql -c 'BEGIN;
    CREATE ROLE featbitapp LOGIN;
    GRANT CONNECT ON DATABASE featbit TO featbitapp;
    GRANT USAGE ON SCHEMA public TO featbitapp;
    GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO featbitapp;
    GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO featbitapp;
    COMMIT;'
printf '%s\n%s\n' "$app_password" "$app_password" | sql -c '\password featbitapp'
echo verify
export PGUSER=featbitapp PGPASSWORD="$app_password"
sql -c 'SELECT 1 FROM public.environments LIMIT 0' >/dev/null
echo ready
'@

$created = $false
try {
    $admin = [pscredential]::new('featbitadmin', $AdminPassword).GetNetworkCredential().Password
    $app = [pscredential]::new('featbitapp', $AppPassword).GetNetworkCredential().Password
    if (!$admin -or !$app -or $admin -ceq $app -or "$admin$app" -match '[\r\n\x00]') {
        throw 'Use distinct, nonempty single-line passwords.'
    }
    kubectl @k --request-timeout=30s create namespace $namespace | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not create temporary namespace $namespace." }
    $created = $true
    $pod | ConvertTo-Json -Depth 10 -Compress | kubectl @k --request-timeout=30s create -f - | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Could not create the PostgreSQL client pod.' }
    kubectl @k --request-timeout=180s wait --for=condition=Ready pod/psql --timeout=150s | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'PostgreSQL client pod did not become ready.' }

    # Feed the client two password lines, then the pinned SQL. Do not log raw output.
    $client = $client.Replace("`r`n", "`n")
    $result = "$admin`n$app`n$($schema -join "`n")`n" |
        kubectl @k --request-timeout=600s exec -i pod/psql -- sh -ec $client init $PostgresHost 2>&1
    if ($result -contains 'already-exists') { throw 'Refusing to overwrite an existing featbit database or featbitapp role.' }
    if ($LASTEXITCODE -ne 0 -or $result -notcontains 'ready') {
        $phase = if ($result -contains 'verify') { 'app login' } elseif ($result -contains 'permissions') { 'role setup' }
                 elseif ($result -contains 'schema') { 'schema import (check PG_TRGM)' } else { 'connection (check DNS, TLS and credentials)' }
        throw "Failed during $phase. Inspect the server before retrying."
    }
    Write-Host "Initialized FeatBit 6.1.5 on $PostgresHost. Use database featbit, user featbitapp and SSL mode VerifyFull."
}
finally {
    $admin = $app = $null
    if ($created) {
        kubectl @k --request-timeout=30s delete namespace $namespace --wait=false | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Warning "Remove temporary namespace $namespace on $context." }
    }
}
