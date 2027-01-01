# Terraform >= 1.7. Neither provider contacts a real account.
mock_provider "azurerm" {}
mock_provider "random" {}

variables {
  existing_postgres        = null
  postgres_peering         = null
  enable_redis             = true
  resource_group_name      = "rg-featbit-marketplace-test"
  tenant_id                = "11111111-2222-3333-4444-555555555555"
  subscription_id          = "66666666-7777-8888-9999-000000000000"
  restrict_aks_api_access  = null # Exercise the secure default even with a local opt-out.
  operator_ipv4            = "192.0.2.14"
  ingress_mode             = null # Use the private default, even with a public tfvars file.
  ingress_hostnames        = null
  enable_cloudflare_tls    = false
  azure_dns_zone           = null
  manage_azure_dns_records = false
  enable_azure_dns_tls     = false
}

run "standard" {
  command = plan

  assert {
    condition = (
      azurerm_kubernetes_cluster.test.default_node_pool[0].node_count == 2 &&
      azurerm_kubernetes_cluster.test.default_node_pool[0].vm_size == "Standard_D4s_v5" &&
      azurerm_postgresql_flexible_server.test[0].sku_name == "B_Standard_B1ms" &&
      azurerm_postgresql_flexible_server.test[0].storage_mb == 32768 &&
      azurerm_managed_redis.test[0].sku_name == "Balanced_B0"
    )
    error_message = "Omitting sizing overrides must preserve the test environment defaults."
  }

  assert {
    condition = (
      azurerm_resource_group.test.name == "rg-featbit-marketplace-test" &&
      output.environment.postgres_managed &&
      length(random_password.admin) == 1 &&
      output.marketplace.postgres.username == "featbitapp" &&
      output.marketplace.postgres.port == 5432 &&
      one(azurerm_kubernetes_cluster.test.api_server_access_profile[0].authorized_ip_ranges) == "192.0.2.14/32" &&
      !azurerm_postgresql_flexible_server.test[0].public_network_access_enabled &&
      azurerm_postgresql_flexible_server_configuration.extensions[0].value == "PG_TRGM" &&
      azurerm_private_dns_zone.zone["pg"].name == "private.postgres.database.azure.com" &&
      length(azurerm_private_dns_zone_virtual_network_link.link) == 3
    )
    error_message = "The cluster, PostgreSQL and DNS must stay isolated."
  }

  assert {
    condition = (
      length(azurerm_private_endpoint.redis) == 1 &&
      azurerm_private_dns_zone.zone["redis"].name == "privatelink.redis.azure.net" &&
      azurerm_managed_redis.test[0].public_network_access == "Disabled" &&
      azurerm_managed_redis.test[0].default_database[0].client_protocol == "Encrypted" &&
      azurerm_managed_redis.test[0].default_database[0].access_keys_authentication_enabled &&
      azurerm_managed_redis.test[0].default_database[0].clustering_policy == "NoCluster" &&
      output.marketplace.tier == "Standard"
    )
    error_message = "Standard needs private, TLS, single-endpoint Redis with key authentication."
  }

  assert {
    condition = (
      length(azurerm_private_dns_a_record.ingress) == 3 &&
      output.cloudflare_tls == null &&
      output.marketplace.ui_host == "ui.featbit.test" &&
      output.marketplace.api_host == "api.featbit.test" &&
      output.marketplace.eval_host == "eval.featbit.test" &&
      azurerm_private_dns_a_record.ingress["eval"].name == "eval" &&
      alltrue([for r in azurerm_private_dns_a_record.ingress : one(r.records) == local.ingress_ip]) &&
      yamldecode(file("traefik.yaml")).service.annotations["service.beta.kubernetes.io/azure-load-balancer-internal"] == "true" &&
      yamldecode(file("traefik.yaml")).service.annotations["service.beta.kubernetes.io/azure-load-balancer-ipv4"] == local.ingress_ip &&
      yamldecode(file("ingress-class.yaml")).metadata.name == output.marketplace.ingress_class
    )
    error_message = "Private ingress, DNS, and the installer must agree."
  }
}

run "private_default" {
  command = plan
  assert {
    condition = (
      output.environment.ingress_mode == "private" &&
      length(azurerm_public_ip.ingress) == 0 &&
      output.environment.public_ip == null &&
      output.environment.public_ip_name == null &&
      output.environment.public_ip_resource_group == null &&
      length(output.environment.public_hosts) == 0 &&
      length(output.public_ingress.dns_a_records) == 0
    )
    error_message = "The default must allocate no public frontend or public DNS entries."
  }
}

run "public_els" {
  command = plan
  variables {
    ingress_mode = "public_els"
    ingress_hostnames = {
      ui   = "ui.featbit.test"
      api  = "api.featbit.test"
      eval = "els.example.com"
    }
  }

  assert {
    condition = (
      length(azurerm_public_ip.ingress) == 1 &&
      output.environment.ingress_mode == "public_els" &&
      output.environment.public_hosts == { eval = "els.example.com" } &&
      output.public_ingress.public_hosts == output.environment.public_hosts &&
      toset(keys(output.public_ingress.dns_a_records)) == toset(["els.example.com"]) &&
      length(azurerm_dns_a_record.ingress) == 0
    )
    error_message = "ELS alone should be selected for publication, with no Azure DNS writes by default."
  }
  assert {
    condition = (
      output.marketplace.ingress_class == "nginx" &&
      alltrue([for k, host in var.ingress_hostnames :
        azurerm_private_dns_a_record.ingress[k].zone_name == host &&
        one(azurerm_private_dns_a_record.ingress[k].records) == local.ingress_ip
      ])
    )
    error_message = "Publishing ELS must preserve all three internal routes and private DNS records."
  }
}

run "public_api_els" {
  command = plan
  variables {
    ingress_mode = "public_api_els"
    ingress_hostnames = {
      ui   = "ui.featbit.test"
      api  = "api.example.com"
      eval = "els.example.com"
    }
  }

  assert {
    condition = (
      length(azurerm_public_ip.ingress) == 1 &&
      azurerm_public_ip.ingress[0].sku == "Standard" &&
      azurerm_public_ip.ingress[0].allocation_method == "Static" &&
      azurerm_public_ip.ingress[0].ip_version == "IPv4" &&
      output.environment.ingress_mode == "public_api_els" &&
      output.environment.public_hosts == { api = "api.example.com", eval = "els.example.com" } &&
      toset(keys(output.public_ingress.dns_a_records)) == toset(["api.example.com", "els.example.com"])
    )
    error_message = "Only API and ELS should share the public IPv4 when the UI is private."
  }

  assert {
    condition = (
      output.marketplace.ingress_class == "nginx" &&
      length(azurerm_private_dns_a_record.ingress) == 3 &&
      alltrue([for r in azurerm_private_dns_a_record.ingress : one(r.records) == local.ingress_ip]) &&
      one(azurerm_kubernetes_cluster.test.api_server_access_profile[0].authorized_ip_ranges) == "192.0.2.14/32" &&
      !azurerm_postgresql_flexible_server.test[0].public_network_access_enabled &&
      azurerm_managed_redis.test[0].public_network_access == "Disabled"
    )
    error_message = "Public ingress must preserve all private routes and the AKS, PostgreSQL and Redis restrictions."
  }
}

run "public_all" {
  command = plan
  variables {
    ingress_mode = "public_all"
    ingress_hostnames = {
      ui   = "ui.example.com"
      api  = "api.example.com"
      eval = "els.example.com"
    }
  }

  assert {
    condition = (
      length(azurerm_public_ip.ingress) == 1 &&
      output.environment.ingress_mode == "public_all" &&
      output.environment.public_hosts == var.ingress_hostnames &&
      toset(keys(output.public_ingress.dns_a_records)) == toset(values(var.ingress_hostnames)) &&
      output.cloudflare_tls == null
    )
    error_message = "Public UI, API and ELS should share one public IP independently of Cloudflare."
  }
}

run "reject_unknown_ingress_mode" {
  command = plan
  variables { ingress_mode = "public" }
  expect_failures = [var.ingress_mode]
}

run "reject_missing_public_hostnames" {
  command = plan
  variables { ingress_mode = "public_api_els" }
  expect_failures = [azurerm_public_ip.ingress]
}

run "reject_local_public_els" {
  command = plan
  variables {
    ingress_mode = "public_els"
    ingress_hostnames = {
      ui   = "ui.example.com"
      api  = "api.example.com"
      eval = "els.featbit.test"
    }
  }
  expect_failures = [azurerm_public_ip.ingress]
}

run "reject_local_public_ui" {
  command = plan
  variables {
    ingress_mode = "public_all"
    ingress_hostnames = {
      ui   = "ui.featbit.test"
      api  = "api.example.com"
      eval = "els.example.com"
    }
  }
  expect_failures = [azurerm_public_ip.ingress]
}

run "reject_missing_operator_ip" {
  command = plan
  variables { operator_ipv4 = null }
  expect_failures = [azurerm_kubernetes_cluster.test]
}

run "unrestricted_aks_api" {
  command = plan
  variables {
    restrict_aks_api_access = false
    operator_ipv4           = null
  }
  assert {
    condition = (
      length(azurerm_kubernetes_cluster.test.api_server_access_profile) == 0 &&
      !azurerm_postgresql_flexible_server.test[0].public_network_access_enabled &&
      azurerm_managed_redis.test[0].public_network_access == "Disabled" &&
      yamldecode(file("traefik.yaml")).service.annotations["service.beta.kubernetes.io/azure-load-balancer-internal"] == "true"
    )
    error_message = "Disabling the AKS API IP restriction must keep ingress, PostgreSQL and Redis private."
  }
}

run "private_hostnames" {
  command = plan
  variables {
    enable_cloudflare_tls = true
    ingress_hostnames = {
      ui   = "test-ui.example.com"
      api  = "test-api.example.com"
      eval = "test-els.example.com"
    }
  }
  assert {
    condition = (
      output.marketplace.ui_host == var.ingress_hostnames.ui &&
      output.marketplace.api_host == var.ingress_hostnames.api &&
      output.marketplace.eval_host == var.ingress_hostnames.eval &&
      length(azurerm_private_dns_zone_virtual_network_link.link) == 5 &&
      alltrue([for key, host in var.ingress_hostnames :
        azurerm_private_dns_a_record.ingress[key].zone_name == host &&
        azurerm_private_dns_a_record.ingress[key].name == "@" &&
        one(azurerm_private_dns_a_record.ingress[key].records) == "10.82.0.240"
      ])
    )
    error_message = "Each hostname must resolve privately to Traefik without masking its parent domain."
  }
  assert {
    condition = (
      output.cloudflare_tls.items[0].kind == "Issuer" &&
      output.cloudflare_tls.items[0].spec.acme.solvers[0].dns01.cloudflare.apiTokenSecretRef.name == "cloudflare-dns-token" &&
      toset(output.cloudflare_tls.items[0].spec.acme.solvers[0].selector.dnsNames) == toset(values(var.ingress_hostnames)) &&
      alltrue([for obj in output.cloudflare_tls.items : obj.metadata.namespace == "featbit"]) &&
      { for obj in output.cloudflare_tls.items : obj.spec.secretName => one(obj.spec.dnsNames) if obj.kind == "Certificate" } == {
        "featbit-ui-tls"  = output.marketplace.ui_host
        "featbit-api-tls" = output.marketplace.api_host
        "featbit-els-tls" = output.marketplace.eval_host
      }
    )
    error_message = "The DNS solver and all three Kubernetes TLS Secrets must match the Marketplace installer."
  }
}

run "reject_acme_for_test_domain" {
  command = plan
  variables { enable_cloudflare_tls = true }
  expect_failures = [output.cloudflare_tls]
}

run "reject_duplicate_hosts" {
  command = plan
  variables {
    ingress_hostnames = { ui = "ui.example.com", api = "ui.example.com", eval = "eval.example.com" }
  }
  expect_failures = [var.ingress_hostnames]
}

run "custom_sizes" {
  command = plan
  variables {
    aks_node_count      = 3
    aks_vm_size         = "Standard_D8s_v5"
    aks_os_disk_size_gb = 256
    postgres_sku_name   = "B_Standard_B2s"
    postgres_storage_mb = 65536
    redis_sku_name      = "Balanced_B1"
  }

  assert {
    condition = (
      azurerm_kubernetes_cluster.test.default_node_pool[0].node_count == 3 &&
      azurerm_kubernetes_cluster.test.default_node_pool[0].vm_size == "Standard_D8s_v5" &&
      azurerm_kubernetes_cluster.test.default_node_pool[0].os_disk_size_gb == 256 &&
      azurerm_postgresql_flexible_server.test[0].sku_name == "B_Standard_B2s" &&
      azurerm_postgresql_flexible_server.test[0].storage_mb == 65536 &&
      azurerm_managed_redis.test[0].sku_name == "Balanced_B1"
    )
    error_message = "Sizing overrides must reach the AKS pool, PostgreSQL and Redis."
  }
}

run "standalone" {
  command = plan
  variables { enable_redis = false }
  assert {
    condition = (
      length(azurerm_managed_redis.test) == 0 &&
      length(azurerm_private_endpoint.redis) == 0 &&
      length(azurerm_subnet.endpoints) == 0 &&
      !contains(keys(azurerm_private_dns_zone.zone), "redis") &&
      length(azurerm_private_dns_zone_virtual_network_link.link) == 2 &&
      output.marketplace.tier == "Standalone" && output.marketplace.redis == null
    )
    error_message = "Standalone must omit Redis and its network resources."
  }
}

run "reject_unsafe_inputs" {
  command = plan
  variables {
    resource_group_name = "production"
    operator_ipv4       = "0.0.0.0/0"
    aks_node_count      = 0
  }
  expect_failures = [var.resource_group_name, var.operator_ipv4, var.aks_node_count]
}

# Seed only the suffix in mock state to verify the ownership guard.
run "seed_managed" {
  command = apply
  plan_options {
    target = [random_id.suffix]
  }
  assert {
    condition     = random_id.suffix.keepers == null
    error_message = "Managed PostgreSQL must preserve the original unmarked suffix."
  }
}

run "reject_switch_to_existing" {
  command = plan
  variables {
    existing_postgres = { host = "db.example.org", username = "featbitapp" }
  }
  expect_failures = [random_id.suffix]
}
