locals {
  # Retain the three private routes and publish only explicitly selected hosts.
  public_host_keys = {
    public_els     = ["eval"]
    public_api_els = ["api", "eval"]
    public_all     = ["api", "eval", "ui"]
  }
  public_hosts = {
    for key in lookup(local.public_host_keys, var.ingress_mode, []) : key => local.ingress_hosts[key]
  }

  public_ingress = {
    ingress_mode             = var.ingress_mode
    public_hosts             = local.public_hosts
    public_ip                = one(azurerm_public_ip.ingress[*].ip_address)
    public_ip_name           = one(azurerm_public_ip.ingress[*].name)
    public_ip_resource_group = one(azurerm_public_ip.ingress[*].resource_group_name)
  }
}

# AKS configures the public load balancer through Traefik's Service. Its control
# plane identity already has access to the node resource group.
resource "azurerm_public_ip" "ingress" {
  count               = length(local.public_hosts) > 0 ? 1 : 0
  name                = "pip-traefik-${local.name}"
  resource_group_name = azurerm_kubernetes_cluster.test.node_resource_group
  location            = azurerm_kubernetes_cluster.test.location
  allocation_method   = "Static"
  ip_version          = "IPv4"
  sku                 = "Standard"
  tags                = local.tags

  lifecycle {
    precondition {
      condition = var.ingress_hostnames != null && alltrue([
        for host in values(local.public_hosts) : !can(regex("[.](test|local|localhost|invalid|example|internal|home[.]arpa)$", host))
      ])
      error_message = "Set ingress_hostnames to names under a domain you control. Public routes require publicly resolvable names."
    }
  }
}
