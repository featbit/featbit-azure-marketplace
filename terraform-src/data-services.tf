locals {
  postgres_managed = var.existing_postgres == null
  postgres = local.postgres_managed ? {
    host     = azurerm_postgresql_flexible_server.test[0].fqdn
    port     = 5432
    database = "featbit"
    username = "featbitapp"
    ssl      = "VerifyFull"
    } : {
    host     = var.existing_postgres.host
    port     = tonumber(lookup(var.existing_postgres, "port", "5432"))
    database = lookup(var.existing_postgres, "database", "featbit")
    username = var.existing_postgres.username
    ssl      = "VerifyFull"
  }
}

# Keep the original resources when upgrading a managed installation to count.
moved {
  from = azurerm_subnet.postgres
  to   = azurerm_subnet.postgres[0]
}

moved {
  from = random_password.admin
  to   = random_password.admin[0]
}

moved {
  from = azurerm_postgresql_flexible_server.test
  to   = azurerm_postgresql_flexible_server.test[0]
}

moved {
  from = azurerm_postgresql_flexible_server_configuration.extensions
  to   = azurerm_postgresql_flexible_server_configuration.extensions[0]
}

resource "azurerm_subnet" "postgres" {
  count                = local.postgres_managed ? 1 : 0
  name                 = "postgres"
  resource_group_name  = azurerm_resource_group.test.name
  virtual_network_name = azurerm_virtual_network.test.name
  address_prefixes     = ["10.82.1.0/24"]
  service_endpoints    = ["Microsoft.Storage"]

  delegation {
    name = "postgres"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "random_password" "admin" {
  count       = local.postgres_managed ? 1 : 0
  length      = 32
  special     = false
  min_lower   = 1
  min_upper   = 1
  min_numeric = 1
}

# The FeatBit release's first SQL script creates the database.
resource "azurerm_postgresql_flexible_server" "test" {
  count                         = local.postgres_managed ? 1 : 0
  name                          = "pg-${local.name}"
  resource_group_name           = azurerm_resource_group.test.name
  location                      = azurerm_resource_group.test.location
  version                       = "17"
  sku_name                      = var.postgres_sku_name
  storage_mb                    = var.postgres_storage_mb
  administrator_login           = "featbitadmin"
  administrator_password        = random_password.admin[0].result
  public_network_access_enabled = false
  delegated_subnet_id           = azurerm_subnet.postgres[0].id
  private_dns_zone_id           = azurerm_private_dns_zone.zone["pg"].id
  tags                          = local.tags

  depends_on = [azurerm_private_dns_zone_virtual_network_link.link["pg"]]
}

resource "azurerm_postgresql_flexible_server_configuration" "extensions" {
  count     = local.postgres_managed ? 1 : 0
  name      = "azure.extensions"
  server_id = azurerm_postgresql_flexible_server.test[0].id
  value     = "PG_TRGM"
}

resource "azurerm_subnet" "endpoints" {
  count                = var.enable_redis ? 1 : 0
  name                 = "private-endpoints"
  resource_group_name  = azurerm_resource_group.test.name
  virtual_network_name = azurerm_virtual_network.test.name
  address_prefixes     = ["10.82.2.0/24"]
}

resource "azurerm_managed_redis" "test" {
  count                     = var.enable_redis ? 1 : 0
  name                      = "redis-${local.name}"
  resource_group_name       = azurerm_resource_group.test.name
  location                  = azurerm_resource_group.test.location
  sku_name                  = var.redis_sku_name
  high_availability_enabled = false
  public_network_access     = "Disabled"
  tags                      = local.tags

  default_database {
    client_protocol                    = "Encrypted"
    clustering_policy                  = "NoCluster"
    access_keys_authentication_enabled = true
  }
}

resource "azurerm_private_endpoint" "redis" {
  count               = var.enable_redis ? 1 : 0
  name                = "pe-redis-${local.name}"
  location            = azurerm_resource_group.test.location
  resource_group_name = azurerm_resource_group.test.name
  subnet_id           = azurerm_subnet.endpoints[0].id
  tags                = local.tags

  private_service_connection {
    name                           = "redis"
    private_connection_resource_id = azurerm_managed_redis.test[0].id
    subresource_names              = ["redisEnterprise"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "redis"
    private_dns_zone_ids = [azurerm_private_dns_zone.zone["redis"].id]
  }
}
