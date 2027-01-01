mock_provider "azurerm" {}
mock_provider "random" {}

variables {
  tenant_id                = "11111111-2222-3333-4444-555555555555"
  subscription_id          = "66666666-7777-8888-9999-000000000000"
  operator_ipv4            = "192.0.2.14"
  existing_postgres        = { host = "db.example.com", username = "flags_app" }
  postgres_peering         = null
  enable_redis             = false
  ingress_mode             = "private"
  ingress_hostnames        = null
  enable_cloudflare_tls    = false
  azure_dns_zone           = null
  manage_azure_dns_records = false
  enable_azure_dns_tls     = false
}

run "reuse_postgres_only" {
  command = plan

  assert {
    condition = (
      !output.environment.postgres_managed &&
      length(azurerm_postgresql_flexible_server.test) == 0 &&
      length(azurerm_postgresql_flexible_server_configuration.extensions) == 0 &&
      length(azurerm_subnet.postgres) == 0 &&
      length(random_password.admin) == 0 && output.bootstrap_password == null &&
      !contains(keys(azurerm_private_dns_zone.zone), "pg") &&
      !contains(keys(azurerm_private_dns_zone_virtual_network_link.link), "pg") &&
      length(azurerm_virtual_network_peering.aks_to_postgres) == 0 &&
      length(azurerm_virtual_network_peering.postgres_to_aks) == 0 &&
      length(azurerm_private_dns_zone_virtual_network_link.postgres) == 0
    )
    error_message = "Existing PostgreSQL must have no managed database, credentials or implicit network changes."
  }
  assert {
    condition = (
      azurerm_kubernetes_cluster.test.default_node_pool[0].node_count >= 2 &&
      output.environment.postgres_host == "db.example.com" &&
      output.marketplace.postgres == {
        host     = "db.example.com"
        username = "flags_app"
        port     = 5432
        database = "featbit"
        ssl      = "VerifyFull"
      } &&
      output.marketplace.tier == "Standalone" && output.marketplace.redis == null &&
      length(azurerm_managed_redis.test) == 0
    )
    error_message = "The Marketplace fields must use the existing login, database defaults and PostgreSQL-only tier."
  }
}

run "reuse_with_redis_and_peering" {
  command = plan
  variables {
    existing_postgres = { host = "db.example.com", username = "flags_app", database = "flags", port = 6432 }
    enable_redis      = true
    postgres_peering = {
      vnet_name                            = "vnet-data"
      resource_group_name                  = "rg-data"
      private_dns_zone_name                = "private.postgres.database.azure.com"
      private_dns_zone_resource_group_name = "rg-dns"
    }
    ingress_mode      = "public_els"
    ingress_hostnames = { ui = "ui.example.com", api = "api.example.com", eval = "eval.example.com" }
  }
  assert {
    condition = (
      output.marketplace.postgres.port == 6432 && output.marketplace.postgres.database == "flags" &&
      length(azurerm_postgresql_flexible_server.test) == 0 &&
      output.marketplace.tier == "Standard" && length(azurerm_managed_redis.test) == 1 &&
      keys(output.public_ingress.public_hosts) == ["eval"]
    )
    error_message = "Existing PostgreSQL must support custom settings, optional Redis and ELS-only publication."
  }
  assert {
    condition = (
      azurerm_virtual_network_peering.aks_to_postgres[0].remote_virtual_network_id == "/subscriptions/66666666-7777-8888-9999-000000000000/resourceGroups/rg-data/providers/Microsoft.Network/virtualNetworks/vnet-data" &&
      azurerm_virtual_network_peering.postgres_to_aks[0].resource_group_name == "rg-data" &&
      azurerm_virtual_network_peering.postgres_to_aks[0].virtual_network_name == "vnet-data" &&
      azurerm_private_dns_zone_virtual_network_link.postgres[0].resource_group_name == "rg-dns" &&
      azurerm_private_dns_zone_virtual_network_link.postgres[0].private_dns_zone_name == "private.postgres.database.azure.com" &&
      !azurerm_private_dns_zone_virtual_network_link.postgres[0].registration_enabled
    )
    error_message = "Create both peers and link the existing private DNS zone in its own resource group."
  }
}

run "peer_with_custom_dns" {
  command = plan
  variables {
    postgres_peering = { vnet_name = "vnet-data", resource_group_name = "rg-data" }
  }
  assert {
    condition     = length(azurerm_virtual_network_peering.postgres_to_aks) == 1 && length(azurerm_private_dns_zone_virtual_network_link.postgres) == 0
    error_message = "Peering must also work without a DNS zone link."
  }
}

run "peer_with_dns_in_same_group" {
  command = plan
  variables {
    postgres_peering = { vnet_name = "vnet-data", resource_group_name = "rg-data", private_dns_zone_name = "db.example.com" }
  }
  assert {
    condition     = azurerm_private_dns_zone_virtual_network_link.postgres[0].resource_group_name == "rg-data"
    error_message = "The DNS resource group defaults to the PostgreSQL VNet's group."
  }
}

run "reject_peering_without_existing_database" {
  command = plan
  variables {
    existing_postgres = null
    postgres_peering  = { vnet_name = "vnet-data", resource_group_name = "rg-data" }
  }
  expect_failures = [azurerm_virtual_network_peering.aks_to_postgres]
}

run "reject_incomplete_dns" {
  command = plan
  variables {
    postgres_peering = { vnet_name = "vnet-data", resource_group_name = "rg-data", private_dns_zone_resource_group_name = "rg-dns" }
  }
  expect_failures = [var.postgres_peering]
}

run "reject_password_in_terraform" {
  command = plan
  variables {
    existing_postgres = { host = "db.example.com", username = "flags_app", password = "invalid-field" }
  }
  expect_failures = [var.existing_postgres]
}

run "reject_incomplete_login" {
  command = plan
  variables { existing_postgres = { host = "db.example.com" } }
  expect_failures = [var.existing_postgres]
}

run "reject_missing_host" {
  command = plan
  variables { existing_postgres = { username = "flags_app" } }
  expect_failures = [var.existing_postgres]
}

run "reject_bad_database" {
  command = plan
  variables { existing_postgres = { host = "db.example.com", username = "flags_app", database = "bad name" } }
  expect_failures = [var.existing_postgres]
}

run "reject_empty_user" {
  command = plan
  variables { existing_postgres = { host = "db.example.com", username = "" } }
  expect_failures = [var.existing_postgres]
}

run "reject_connection_uri" {
  command = plan
  variables { existing_postgres = { host = "postgres://db.example.com", username = "flags_app" } }
  expect_failures = [var.existing_postgres]
}

run "reject_bad_port" {
  command = plan
  variables { existing_postgres = { host = "db.example.com", username = "flags_app", port = 65536 } }
  expect_failures = [var.existing_postgres]
}

# Seed only the suffix in mock state to verify the ownership guard.
run "seed_existing" {
  command = apply
  plan_options {
    target = [random_id.suffix]
  }
}

run "reject_switch_to_managed" {
  variables { existing_postgres = null }
  command         = plan
  expect_failures = [random_id.suffix]
}
