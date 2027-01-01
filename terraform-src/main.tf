locals {
  name = "fbmp-${random_id.suffix.hex}"
  tags = {
    purpose    = "featbit-marketplace-test"
    managed_by = "terraform"
  }
  # Keep the high address in the AKS subnet free for the internal load balancer.
  aks_subnet = "10.82.0.0/24"
  ingress_ip = cidrhost(local.aks_subnet, 240)
  ingress_hosts = var.ingress_hostnames == null ? {
    ui   = "ui.featbit.test"
    api  = "api.featbit.test"
    eval = "eval.featbit.test"
  } : var.ingress_hostnames

  # Both cert-manager issuers write the same Marketplace TLS Secret names.
  tls_secrets = { ui = "featbit-ui-tls", api = "featbit-api-tls", eval = "featbit-els-tls" }

  # With real domains, keep private answers scoped to the three names, leaving sibling records visible.
  app_zones = var.ingress_hostnames == null ? tomap({ app = "featbit.test" }) : tomap(local.ingress_hosts)
  dns_zones = merge(
    local.app_zones,
    local.postgres_managed ? { pg = "private.postgres.database.azure.com" } : {},
    var.enable_redis ? { redis = "privatelink.redis.azure.net" } : {}
  )
}

resource "random_id" "suffix" {
  byte_length = 5

  # This ID exists in every stack. Older stacks have no keepers and own their
  # database. Preserve the original choice without rotating any resource names.
  keepers = local.postgres_managed ? null : { postgres_mode = "external" }

  lifecycle {
    ignore_changes = [keepers]
    postcondition {
      condition     = try(self.keepers.postgres_mode, "managed") == (local.postgres_managed ? "managed" : "external")
      error_message = "Changing PostgreSQL ownership in place could delete the managed database. Use a fresh Terraform state and resource group for a different mode."
    }
  }
}

resource "azurerm_resource_group" "test" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

resource "azurerm_virtual_network" "test" {
  name                = "vnet-${local.name}"
  address_space       = ["10.82.0.0/16"]
  location            = azurerm_resource_group.test.location
  resource_group_name = azurerm_resource_group.test.name
  tags                = local.tags
}

resource "azurerm_subnet" "aks" {
  name                 = "aks"
  resource_group_name  = azurerm_resource_group.test.name
  virtual_network_name = azurerm_virtual_network.test.name
  address_prefixes     = [local.aks_subnet]
}

resource "azurerm_private_dns_zone" "zone" {
  for_each            = local.dns_zones
  name                = each.value
  resource_group_name = azurerm_resource_group.test.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "link" {
  for_each              = azurerm_private_dns_zone.zone
  name                  = "link-${local.name}"
  private_dns_zone_name = each.value.name
  resource_group_name   = azurerm_resource_group.test.name
  virtual_network_id    = azurerm_virtual_network.test.id
  registration_enabled  = false
  tags                  = local.tags
}

resource "azurerm_private_dns_a_record" "ingress" {
  for_each            = local.ingress_hosts
  name                = var.ingress_hostnames == null ? each.key : "@"
  zone_name           = azurerm_private_dns_zone.zone[var.ingress_hostnames == null ? "app" : each.key].name
  resource_group_name = azurerm_resource_group.test.name
  ttl                 = 60
  records             = [local.ingress_ip]
}

resource "azurerm_user_assigned_identity" "aks" {
  name                = "id-aks-${local.name}"
  location            = azurerm_resource_group.test.location
  resource_group_name = azurerm_resource_group.test.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "aks_network" {
  scope                            = azurerm_subnet.aks.id
  role_definition_name             = "Network Contributor"
  principal_id                     = azurerm_user_assigned_identity.aks.principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_kubernetes_cluster" "test" {
  name                = "aks-${local.name}"
  location            = azurerm_resource_group.test.location
  resource_group_name = azurerm_resource_group.test.name
  node_resource_group = "${var.resource_group_name}-nodes-${random_id.suffix.hex}"
  dns_prefix          = local.name
  sku_tier            = "Free"
  tags                = local.tags

  # OIDC cannot be disabled after activation. Leave it provider-managed when
  # Azure DNS TLS is off so removing the solver does not replace the cluster.
  oidc_issuer_enabled       = var.enable_azure_dns_tls ? true : null
  workload_identity_enabled = var.enable_azure_dns_tls ? true : null

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks.id]
  }

  lifecycle {
    precondition {
      condition     = !var.restrict_aks_api_access || var.operator_ipv4 != null
      error_message = "Set operator_ipv4 to your public IPv4 address when restrict_aks_api_access is true."
    }
  }

  dynamic "api_server_access_profile" {
    for_each = var.restrict_aks_api_access ? var.operator_ipv4[*] : []
    iterator = ip
    content {
      authorized_ip_ranges = ["${ip.value}/32"]
    }
  }

  default_node_pool {
    name            = "system"
    node_count      = var.aks_node_count
    vm_size         = var.aks_vm_size
    os_disk_size_gb = var.aks_os_disk_size_gb
    os_sku          = "Ubuntu"
    vnet_subnet_id  = azurerm_subnet.aks.id

    upgrade_settings {
      max_surge = "10%"
    }
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    pod_cidr            = "10.83.0.0/16"
    service_cidr        = "10.84.0.0/16"
    dns_service_ip      = "10.84.0.10"
    outbound_type       = "loadBalancer"
    load_balancer_sku   = "standard"
  }

  depends_on = [azurerm_role_assignment.aks_network]
}
