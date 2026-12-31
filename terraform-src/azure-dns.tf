variable "azure_dns_zone" {
  description = "Existing public Azure DNS zone in this subscription. Use the lowercase zone name without a trailing dot."
  type = object({
    name                = string
    resource_group_name = string
  })
  default = null

  validation {
    condition = var.azure_dns_zone == null ? true : try(
      length(var.azure_dns_zone.name) <= 253 &&
      can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", var.azure_dns_zone.name)) &&
      !can(regex("(^|[.])(test|local|localhost|invalid|example|internal|home[.]arpa)$", var.azure_dns_zone.name)) &&
      can(regex("^[a-zA-Z0-9._()-]{1,90}$", var.azure_dns_zone.resource_group_name)) &&
      !endswith(var.azure_dns_zone.resource_group_name, "."),
      false
    )
    error_message = "Supply a public DNS zone name in lowercase without a wildcard or trailing dot, and its Azure resource group name."
  }
}

variable "manage_azure_dns_records" {
  description = "Create public A records for the hosts selected by ingress_mode in the existing Azure DNS zone."
  type        = bool
  default     = false
  nullable    = false
}

variable "enable_azure_dns_tls" {
  description = "Enable AKS Workload Identity and federate cert-manager for DNS-01 in the existing Azure DNS zone."
  type        = bool
  default     = false
  nullable    = false
}

# DNS-01 needs authority for every certificate, including private hosts.
# A-record management alone needs authority only for public routes.
data "azurerm_dns_zone" "public" {
  count               = var.manage_azure_dns_records || var.enable_azure_dns_tls ? 1 : 0
  name                = var.azure_dns_zone.name
  resource_group_name = var.azure_dns_zone.resource_group_name

  lifecycle {
    precondition {
      condition     = var.azure_dns_zone != null
      error_message = "Set azure_dns_zone to an existing public Azure DNS zone in this subscription."
    }
    precondition {
      condition     = !var.manage_azure_dns_records || length(local.public_hosts) > 0
      error_message = "Public DNS A records require public_els, public_api_els or public_all ingress."
    }
    precondition {
      condition     = !var.enable_azure_dns_tls || !var.enable_cloudflare_tls
      error_message = "Choose one DNS-01 solver. Azure DNS and Cloudflare TLS cannot both be enabled."
    }
    precondition {
      condition = var.azure_dns_zone == null ? true : (
        var.ingress_hostnames != null && alltrue([
          for key, host in local.ingress_hosts :
          host == var.azure_dns_zone.name || endswith(host, ".${var.azure_dns_zone.name}")
          if var.enable_azure_dns_tls || contains(keys(local.public_hosts), key)
        ])
      )
      error_message = "Provide custom ingress_hostnames in azure_dns_zone. Azure DNS TLS requires all three names in the zone. A records alone require only the public names."
    }
  }
}

resource "azurerm_dns_a_record" "ingress" {
  for_each            = var.manage_azure_dns_records ? local.public_hosts : {}
  name                = each.value == data.azurerm_dns_zone.public[0].name ? "@" : trimsuffix(each.value, ".${data.azurerm_dns_zone.public[0].name}")
  resource_group_name = data.azurerm_dns_zone.public[0].resource_group_name
  zone_name           = data.azurerm_dns_zone.public[0].name
  ttl                 = 60
  records             = [azurerm_public_ip.ingress[0].ip_address]
  tags                = local.tags
}

resource "azurerm_user_assigned_identity" "cert_manager" {
  count               = var.enable_azure_dns_tls ? 1 : 0
  name                = "id-cert-manager-${local.name}"
  location            = azurerm_resource_group.test.location
  resource_group_name = azurerm_resource_group.test.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "cert_manager" {
  count                            = var.enable_azure_dns_tls ? 1 : 0
  scope                            = data.azurerm_dns_zone.public[0].id
  role_definition_name             = "DNS Zone Contributor"
  principal_id                     = azurerm_user_assigned_identity.cert_manager[0].principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_federated_identity_credential" "cert_manager" {
  count                     = var.enable_azure_dns_tls ? 1 : 0
  name                      = "cert-manager"
  user_assigned_identity_id = azurerm_user_assigned_identity.cert_manager[0].id
  issuer                    = azurerm_kubernetes_cluster.test.oidc_issuer_url
  subject                   = "system:serviceaccount:cert-manager:cert-manager"
  audience                  = ["api://AzureADTokenExchange"]
}
