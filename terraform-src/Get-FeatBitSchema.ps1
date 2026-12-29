#requires -Version 7.3
# Return the entire verified FeatBit schema as one string. Never stream a partial schema to psql.
[CmdletBinding()]
param([string] $FeatBitRepo)

$ErrorActionPreference = 'Stop'
$commit = 'd2c8fc559268122c71611137a357f3465beac548'
$directory = 'infra/postgresql/docker-entrypoint-initdb.d'
# FeatBit 6.1.5, in migration order. Pin SHA-256 of the Git blobs, before text conversion.
$digests = [ordered]@{
    'v0.0.0.sql' = '6430f52194df01c418db638ebe0938f34f767f3664c2e68f75b68ea35b15638f'
    'v5.0.4.sql' = 'f4b3e2ac155172b4493976148fe00fe8c2f6c946671dfeea0e83641e6ea7f2e7'
    'v5.0.5.sql' = '3ee35bf61de1b8bb6da278c2fe1dac8729b25a202b7aca2ed80fe90fbd48d63b'
    'v5.1.0.sql' = '074ba912a827502e77063837ad147ebba974e55e6c3575bce9f20a715fb81509'
    'v5.2.0.sql' = '141aa845aeb41a373097f41153810bea1dc0fa33c377a0e5eb5ce2fc67738cf7'
    'v5.2.1.sql' = '111a6b2b17d47797aa939c40c1b46092db6bdb36285a6220949f3dfa69eebff6'
    'v5.3.0.sql' = 'f151dbea49b52ebcf35d5aa7b8097a798b36263aa900a5c4a9dcfdebee9fb6b9'
    'v5.3.2.sql' = 'addf09a953b6183be3eec9ee4b95901e870ba1d63ef2d93e48664a1cfed109e9'
    'v5.4.0.sql' = '8d466ac37d2097de549602d7396e6392e28627acd744ce005a5cb47d3cebfb22'
    'v5.4.1.sql' = '73b762870d6d67bd4be1477bd788483219209ddf534cfaad80dd7a8fc29dc7d8'
    'v6.0.0.sql' = '13d8149cb2795ebe74de1ba95da3311e55fd07766b9896a0b3522ec29d898671'
    'v6.1.0.sql' = '91c5166241dd897a8301e89a3f67edf681707f1153d74d54d7173004611074cc'
}

# Read raw bytes from the tagged Git objects, independent of the working tree and its line endings.
function Read-SchemaBlob([string] $Path) {
    $start = [Diagnostics.ProcessStartInfo]::new('git')
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    foreach ($arg in @('--no-replace-objects', '-C', $FeatBitRepo, 'cat-file', 'blob', "${commit}:$Path")) {
        $start.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($start)
    $buffer = [IO.MemoryStream]::new()
    try {
        $process.StandardOutput.BaseStream.CopyTo($buffer)
        $process.WaitForExit()
        if ($process.ExitCode -ne 0) { throw "Cannot read $Path from the FeatBit 6.1.5 Git objects." }
        return ,$buffer.ToArray()
    } finally {
        $buffer.Dispose()
        $process.Dispose()
    }
}

if ($FeatBitRepo) {
    $tag = git --no-replace-objects -C $FeatBitRepo rev-parse --verify 'refs/tags/6.1.5^{commit}'
    if ($LASTEXITCODE -ne 0 -or $tag -cne $commit) { throw 'Expected the original FeatBit 6.1.5 tag in -FeatBitRepo.' }
}

# Keep SQL entirely in memory. Only the exact bytes checked below are decoded and returned.
$schema = foreach ($name in $digests.Keys) {
    $path = "$directory/$name"
    if ($FeatBitRepo) {
        $bytes = Read-SchemaBlob $path
    } else {
        $uri = "https://raw.githubusercontent.com/featbit/featbit/$commit/$path"
        try {
            $response = Invoke-WebRequest -Uri $uri -TimeoutSec 30 -MaximumRedirection 0 -ErrorAction Stop
            try { $bytes = $response.RawContentStream.ToArray() }
            finally { $response.RawContentStream.Dispose() }
        } catch {
            throw "Could not download FeatBit 6.1.5 SQL file $name. Check access to raw.githubusercontent.com or use -FeatBitRepo. $($_.Exception.Message)"
        }
    }
    $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    if ($digest -ne $digests[$name]) { throw "SHA-256 mismatch for FeatBit 6.1.5 SQL file $name. Database setup aborted." }
    [Text.Encoding]::UTF8.GetString($bytes)
}
# Some release files have no final newline.
$schema -join "`n"
