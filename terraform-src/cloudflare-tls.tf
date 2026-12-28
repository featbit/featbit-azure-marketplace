# Read with 'terraform output -json cloudflare_tls' after apply.
# cert-manager runs inside the prepared cluster. DNS credentials and keys stay out of Terraform.
variable "enable_cloudflare_tls" {
  type        = bool
  default     = false
  nullable    = false
  description = "Generate a cert-manager Issuer and three Certificates for Let's Encrypt DNS-01 with Cloudflare."
}

locals {
  tls_secrets = { ui = "featbit-ui-tls", api = "featbit-api-tls", eval = "featbit-els-tls" }
  issuer_name = "featbit-letsencrypt"
}

output "cloudflare_tls" {
  description = "Optional Kubernetes manifest for the test cluster. Apply after cert-manager and its Cloudflare API token are ready."
  precondition {
    condition = !var.enable_cloudflare_tls || (
      var.ingress_hostnames != null &&
      alltrue([for host in values(local.ingress_hosts) : !endswith(host, ".test")])
    )
    error_message = "Set ingress_hostnames to names under a public domain you control before enabling Cloudflare DNS-01."
  }

  value = var.enable_cloudflare_tls ? {
    apiVersion = "v1"
    kind       = "List"
    items = concat([{
      apiVersion = "cert-manager.io/v1"
      kind       = "Issuer"
      metadata   = { name = local.issuer_name, namespace = "featbit" }
      spec = {
        acme = {
          server              = "https://acme-v02.api.letsencrypt.org/directory"
          privateKeySecretRef = { name = "featbit-acme-account" }
          solvers = [{
            selector = { dnsNames = values(local.ingress_hosts) }
            dns01 = {
              cloudflare = {
                apiTokenSecretRef = { name = "cloudflare-dns-token", key = "api-token" }
              }
            }
          }]
        }
      }
      }], [for key, hostname in local.ingress_hosts : {
      apiVersion = "cert-manager.io/v1"
      kind       = "Certificate"
      metadata   = { name = local.tls_secrets[key], namespace = "featbit" }
      spec = {
        secretName = local.tls_secrets[key]
        issuerRef  = { kind = "Issuer", name = local.issuer_name }
        dnsNames   = [hostname]
      }
    }])
  } : null
}
