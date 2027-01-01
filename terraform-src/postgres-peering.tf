# Optional two-way routing to an existing VNet in the same subscription.
# Leave unset for networks managed by the customer.
variable "postgres_peering" {
  description = "Peer the new AKS VNet with the PostgreSQL VNet. Optionally link an existing private DNS zone to AKS. Requires existing_postgres."
  type = object({
    vnet_name                            = string
    resource_group_name                  = string
    private_dns_zone_name                = optional(string)
    private_dns_zone_resource_group_name = optional(string)
  })
  default = null

  validation {
    condition = var.postgres_peering == null ? true : (
      can(regex("^[a-zA-Z0-9._-]+$", var.postgres_peering.vnet_name)) &&
      can(regex("^[^/[:space:]]+$", var.postgres_peering.resource_group_name)) &&
      (var.postgres_peering.private_dns_zone_name == null ?
        var.postgres_peering.private_dns_zone_resource_group_name == null :
        can(regex("^[a-zA-Z0-9-]+([.][a-zA-Z0-9-]+)+$", var.postgres_peering.private_dns_zone_name)) &&
        (var.postgres_peering.private_dns_zone_resource_group_name == null ||
        can(regex("^[^/[:space:]]+$", var.postgres_peering.private_dns_zone_resource_group_name)))
      )
    )
    error_message = "Supply the PostgreSQL VNet and resource group names, not resource IDs. Only set a DNS resource group with a private DNS zone name."
  }
}

resource "azurerm_virtual_network_peering" "aks_to_postgres" {
  count                        = var.postgres_peering == null ? 0 : 1
  name                         = "to-postgres-${local.name}"
  resource_group_name          = azurerm_resource_group.test.name
  virtual_network_name         = azurerm_virtual_network.test.name
  remote_virtual_network_id    = "/subscriptions/${var.subscription_id}/resourceGroups/${var.postgres_peering.resource_group_name}/providers/Microsoft.Network/virtualNetworks/${var.postgres_peering.vnet_name}"
  allow_virtual_network_access = true
  allow_forwarded_traffic      = false

  lifecycle {
    precondition {
      condition     = !local.postgres_managed
      error_message = "Set existing_postgres before enabling postgres_peering."
    }
  }
}

resource "azurerm_virtual_network_peering" "postgres_to_aks" {
  count                        = var.postgres_peering == null ? 0 : 1
  name                         = "to-aks-${local.name}"
  resource_group_name          = var.postgres_peering.resource_group_name
  virtual_network_name         = var.postgres_peering.vnet_name
  remote_virtual_network_id    = azurerm_virtual_network.test.id
  allow_virtual_network_access = true
  allow_forwarded_traffic      = false

  # AzureRM requires sequential peering operations, including during destroy.
  depends_on = [azurerm_virtual_network_peering.aks_to_postgres]
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  count                 = try(var.postgres_peering.private_dns_zone_name, null) == null ? 0 : 1
  name                  = "link-aks-${local.name}"
  resource_group_name   = coalesce(var.postgres_peering.private_dns_zone_resource_group_name, var.postgres_peering.resource_group_name)
  private_dns_zone_name = var.postgres_peering.private_dns_zone_name
  virtual_network_id    = azurerm_virtual_network.test.id
  registration_enabled  = false
  tags                  = local.tags
}
