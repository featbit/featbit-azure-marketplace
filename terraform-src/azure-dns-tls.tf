# Read by Prepare-Cluster.ps1 -ConfigureAzureTls. Only public identifiers go
# into these manifests. cert-manager creates and renews the keys inside AKS.
locals {
  azure_issuer_name      = "featbit-azure-letsencrypt"
  azure_tls_labels       = { "featbit.co/managed-by" = "azure-dns-tls" }
  cert_manager_client_id = one(azurerm_user_assigned_identity.cert_manager[*].client_id)
}

output "azure_dns_tls" {
  description = "Optional cert-manager chart values, Azure DNS ClusterIssuer and FeatBit Certificates."
  value = var.enable_azure_dns_tls ? {
    helm_values = {
      crds = { enabled = true }
      serviceAccount = {
        name = "cert-manager"
        annotations = {
          "azure.workload.identity/client-id" = local.cert_manager_client_id
          "azure.workload.identity/tenant-id" = var.tenant_id
        }
      }
      # Roll the controller pods if the federated identity changes.
      podLabels = merge(local.azure_tls_labels, {
        "azure.workload.identity/use" = "true"
        "featbit.co/azure-client-id"  = local.cert_manager_client_id
      })
      # The private zones in the VNet hide public ACME TXT records.
      dns01RecursiveNameservers     = "8.8.8.8:53,8.8.4.4:53"
      dns01RecursiveNameserversOnly = true
    }
    issuer = {
      apiVersion = "cert-manager.io/v1"
      kind       = "ClusterIssuer"
      metadata   = { name = local.azure_issuer_name, labels = local.azure_tls_labels }
      spec = {
        acme = {
          server              = "https://acme-v02.api.letsencrypt.org/directory"
          privateKeySecretRef = { name = "featbit-azure-acme-account" }
          solvers = [{
            selector = { dnsNames = values(local.ingress_hosts) }
            dns01 = {
              azureDNS = {
                environment       = "AzurePublicCloud"
                subscriptionID    = var.subscription_id
                resourceGroupName = try(var.azure_dns_zone.resource_group_name, null)
                hostedZoneName    = try(var.azure_dns_zone.name, null)
                managedIdentity   = { clientID = local.cert_manager_client_id }
              }
            }
          }]
        }
      }
    }
    certificates = [for key, hostname in local.ingress_hosts : {
      apiVersion = "cert-manager.io/v1"
      kind       = "Certificate"
      metadata   = { name = local.tls_secrets[key], namespace = "featbit", labels = local.azure_tls_labels }
      spec = {
        secretName     = local.tls_secrets[key]
        secretTemplate = { labels = local.azure_tls_labels }
        issuerRef      = { kind = "ClusterIssuer", name = local.azure_issuer_name }
        dnsNames       = [hostname]
        privateKey     = { rotationPolicy = "Always" }
      }
    }]
  } : null
}
