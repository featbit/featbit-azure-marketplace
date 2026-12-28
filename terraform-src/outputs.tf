output "environment" {
  description = "Nonsecret identifiers for preparing this specific cluster."
  value = {
    tenant_id       = var.tenant_id
    subscription_id = var.subscription_id
    resource_group  = azurerm_resource_group.test.name
    cluster_name    = azurerm_kubernetes_cluster.test.name
    cluster_id      = azurerm_kubernetes_cluster.test.id
    ingress_ip      = local.ingress_ip
    postgres_host   = azurerm_postgresql_flexible_server.test.fqdn
    redis_name      = var.enable_redis ? azurerm_managed_redis.test[0].name : null
  }
}

output "marketplace" {
  description = "Nonsecret installation fields. Complete the bootstrap before installing from Marketplace."
  value = {
    cluster       = azurerm_kubernetes_cluster.test.name
    ingress_class = "nginx"
    ui_host       = "ui.${azurerm_private_dns_zone.zone["app"].name}"
    api_host      = "api.${azurerm_private_dns_zone.zone["app"].name}"
    eval_host     = "eval.${azurerm_private_dns_zone.zone["app"].name}"
    postgres      = { host = azurerm_postgresql_flexible_server.test.fqdn, port = 5432, database = "featbit", username = "featbitapp", ssl = "VerifyFull" }
    tier          = var.enable_redis ? "Standard" : "Standalone"
    redis = var.enable_redis ? {
      host = azurerm_managed_redis.test[0].hostname
      port = azurerm_managed_redis.test[0].default_database[0].port
      tls  = true
    } : null
  }
}

output "bootstrap_password" {
  description = "Private input for Initialize-Database.ps1 only. Never enter this admin password in Marketplace."
  value       = random_password.admin.result
  sensitive   = true
}
