#requires -Version 7.3
# Return Helm values without fetching live resources. Never copy arbitrary annotations,
# defaults or paths from another controller onto the internet-facing listener.
param(
    [Parameter(Mandatory)] [pscustomobject] $Environment,
    [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Ingress
)
$ErrorActionPreference = 'Stop'
$components = [ordered]@{ api = 'api'; eval = 'els' }
switch ($Environment.ingress_mode) {
    'public_api_els' {}
    'public_all' { $components.ui = 'ui' }
    default { throw 'Refusing to render routes for a private or unknown ingress mode.' }
}

$routes = foreach ($key in $components.Keys) {
    $hostname = $Environment.public_hosts.$key
    $component = $components[$key]
    $service = "featbit-$component"
    $name = "$service-ingress"
    $source = @($Ingress | Where-Object { $_.metadata.name -eq $name })
    if ($source.Count -ne 1) { throw "Expected Marketplace Ingress featbit/$name. Install FeatBit first." }

    $spec = $source[0].spec
    $rule = $spec.rules[0]
    $path = $rule.http.paths[0]
    if (!$hostname -or $spec.ingressClassName -ne 'nginx' -or
        $spec.rules.Count -ne 1 -or $rule.host -cne $hostname -or
        $rule.http.paths.Count -ne 1 -or $path.path -ne '/' -or
        $path.backend.service.name -ne $service -or $path.backend.service.port.number -ne 80) {
        throw "Unexpected host, ingress class or backend on $name. Check Marketplace and Terraform inputs."
    }
    $tls = @($spec.tls | Where-Object { $_.hosts -contains $hostname -and $_.secretName })
    if ($tls.Count -ne 1) { throw "Expected a matching TLS Secret reference on $name for $hostname." }

    @{
        apiVersion = 'networking.k8s.io/v1'
        kind = 'Ingress'
        metadata = @{
            name = "featbit-public-$component"
            namespace = 'featbit'
            labels = @{ 'featbit.co/exposure' = 'public' }
            annotations = @{
                'traefik.ingress.kubernetes.io/router.entrypoints' = 'websecure'
                'traefik.ingress.kubernetes.io/router.tls' = 'true'
            }
        }
        spec = @{
            ingressClassName = 'featbit-public'
            tls = @(@{ hosts = @($hostname); secretName = $tls[0].secretName })
            rules = @(@{
                host = $hostname
                http = @{ paths = @(@{
                    path = '/'
                    pathType = 'Prefix'
                    backend = @{ service = @{ name = $service; port = @{ number = 80 } } }
                }) }
            })
        }
    }
}

@{
    providers = @{
        kubernetesIngress = @{ ingressEndpoint = @{ ip = $Environment.public_ip } }
    }
    service = @{
        annotations = @{
            'service.beta.kubernetes.io/azure-pip-name' = $Environment.public_ip_name
            'service.beta.kubernetes.io/azure-load-balancer-resource-group' = $Environment.public_ip_resource_group
        }
    }
    extraObjects = @($routes)
}
