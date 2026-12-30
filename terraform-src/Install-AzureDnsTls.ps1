# Called only by Prepare-Cluster.ps1 after target verification and confirmation.
function Install-AzureDnsTls {
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)] [string] $Kubeconfig,
        [Parameter(Mandatory)] [string] $Context,
        [Parameter(Mandatory)] [string] $Cache
    )
    $k = @('--kubeconfig', $Kubeconfig, '--context', $Context)
    $owner = 'azure-dns-tls'
    $issuerName = $Config.issuer.metadata.name
    $accountName = $Config.issuer.spec.acme.privateKeySecretRef.name

    # cert-manager is cluster-wide. Only update a release from this example.
    $crd = kubectl @k get crd certificates.cert-manager.io --ignore-not-found -o name
    $controller = kubectl @k -n cert-manager get deployment cert-manager --ignore-not-found -o json | ConvertFrom-Json
    $operation = @('install')
    if ($controller) {
        if ($controller.spec.template.metadata.labels.'featbit.co/managed-by' -ne $owner -or
            $controller.metadata.annotations.'meta.helm.sh/release-name' -ne 'cert-manager') {
            throw 'Refusing to replace an existing cert-manager controller.'
        }
        $operation = @('upgrade', '--reset-values')
    } elseif ($crd) {
        throw 'Found an existing cert-manager installation. Configure its issuer separately.'
    }

    # Check every destination before making changes. Only request metadata in Secret output.
    $existing = @()
    $issuer = $null
    if ($crd) {
        $issuer = kubectl @k get clusterissuer $issuerName --ignore-not-found -o json | ConvertFrom-Json
        if ($issuer -and $issuer.metadata.labels.'featbit.co/managed-by' -ne $owner) {
            throw "Refusing to take over ClusterIssuer $issuerName."
        }
        $existing = (kubectl @k -n featbit get certificates.cert-manager.io -o json | ConvertFrom-Json).items
    }
    if (!$issuer -and (kubectl @k -n cert-manager get secret $accountName --ignore-not-found -o name)) {
        throw "Refusing to reuse an unmanaged ACME account Secret $accountName."
    }
    foreach ($cert in $Config.certificates) {
        $name = $cert.spec.secretName
        $matchesForSecret = @($existing | Where-Object { $_.metadata.name -eq $name -or $_.spec.secretName -eq $name })
        foreach ($found in $matchesForSecret) {
            if ($found.metadata.labels.'featbit.co/managed-by' -ne $owner -or $found.metadata.name -ne $name -or
                $found.spec.secretName -ne $name -or $found.spec.issuerRef.kind -ne 'ClusterIssuer' -or
                $found.spec.issuerRef.name -ne $issuerName) {
                throw "Refusing to take over an existing Certificate for $name."
            }
        }
        $secret = kubectl @k -n featbit get secret $name --ignore-not-found -o 'jsonpath={.metadata.name}/{.metadata.labels.featbit\.co/managed-by}'
        if ($secret -and ($matchesForSecret.Count -ne 1 -or $secret -ne "$name/$owner")) {
            throw "Refusing to overwrite an existing TLS Secret $name."
        }
    }

    # The chart's startup API check waits for the cert-manager webhook.
    $options = @('--repo', 'https://charts.jetstack.io', '--version', 'v1.22.0',
        '--kubeconfig', $Kubeconfig, '--kube-context', $Context, '--repository-cache', $Cache,
        '--repository-config', (Join-Path $Cache 'cert-manager-repositories.yaml'),
        '--namespace', 'cert-manager', '--create-namespace', '--wait', '--timeout', '5m', '--values', '-')
    $Config.helm_values | ConvertTo-Json -Depth 16 -Compress | helm @operation cert-manager cert-manager @options

    if (!(kubectl @k get namespace featbit --ignore-not-found -o name)) {
        kubectl @k create namespace featbit
    }
    $Config.issuer | ConvertTo-Json -Depth 16 -Compress | kubectl @k apply -f -
    kubectl @k wait --for=condition=Ready "clusterissuer/$issuerName" --timeout=3m
    $certificates = @{ apiVersion = 'v1'; kind = 'List'; items = $Config.certificates }
    $certificates | ConvertTo-Json -Depth 16 -Compress | kubectl @k -n featbit apply -f -
    $resources = @($Config.certificates | ForEach-Object { "certificate/$($_.metadata.name)" })
    kubectl @k -n featbit wait --for=condition=Ready @resources --timeout=15m
}
