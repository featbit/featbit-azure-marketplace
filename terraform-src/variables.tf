variable "subscription_id" {
  type        = string
  description = "Explicit test subscription. For a preview it must be in the offer's Preview audience."
  validation {
    condition     = can(regex("(?i)^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", var.subscription_id)) && var.subscription_id != "00000000-0000-0000-0000-000000000000"
    error_message = "Supply the test subscription GUID."
  }
}

variable "tenant_id" {
  type        = string
  description = "Microsoft Entra tenant of the test subscription."
  validation {
    condition     = can(regex("(?i)^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$", var.tenant_id)) && var.tenant_id != "00000000-0000-0000-0000-000000000000"
    error_message = "Supply the test tenant GUID."
  }
}

variable "restrict_aks_api_access" {
  type        = bool
  description = "Restrict the public AKS API to the operator's IPv4 address. Setting false allows connections from any IP."
  default     = true
  nullable    = false
}

variable "operator_ipv4" {
  type        = string
  description = "Public egress IPv4 address without a subnet mask. Required when restrict_aks_api_access is true."
  default     = null
  validation {
    condition     = var.operator_ipv4 == null || (can(cidrnetmask("${var.operator_ipv4}/32")) && var.operator_ipv4 != "0.0.0.0")
    error_message = "Enter one IPv4 address without a subnet mask."
  }
}

variable "location" {
  type        = string
  description = "Azure region with available AKS, PostgreSQL and (when enabled) Managed Redis capacity."
  default     = "westus3"
}

variable "resource_group_name" {
  type        = string
  default     = "rg-featbit-marketplace-test"
  description = "A NEW disposable resource group. Use a suffix if the name is taken."
  validation {
    condition     = can(regex("^rg-featbit-marketplace-test(-[a-z0-9]{1,12})?$", var.resource_group_name))
    error_message = "Use rg-featbit-marketplace-test or add a short lowercase alphanumeric suffix after a hyphen."
  }
}

variable "ingress_mode" {
  type        = string
  description = "Keep all routes private, publish only the Evaluation Server (ELS), publish API and ELS, or publish all three hosts."
  default     = "private"
  nullable    = false
  validation {
    condition     = contains(["private", "public_els", "public_api_els", "public_all"], var.ingress_mode)
    error_message = "Set ingress_mode to private, public_els, public_api_els, or public_all."
  }
}

variable "ingress_hostnames" {
  type        = object({ ui = string, api = string, eval = string })
  description = "UI, API and Evaluation Server hostnames. Required for public modes. Each custom hostname also has a private DNS zone."
  default     = null
  validation {
    condition = var.ingress_hostnames == null ? true : (
      length(distinct(values(var.ingress_hostnames))) == 3 &&
      alltrue([for host in values(var.ingress_hostnames) :
        can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", host)) &&
        try(length(host) <= 253, false)
      ])
    )
    error_message = "Use three distinct lowercase DNS hostnames without schemes, ports or paths."
  }
}

variable "aks_node_count" {
  type        = number
  description = "Number of Linux nodes in the AKS system pool."
  default     = 2
  nullable    = false
  validation {
    condition     = var.aks_node_count >= 2 && floor(var.aks_node_count) == var.aks_node_count
    error_message = "Use a whole number of at least two nodes for the AKS system pool."
  }
}

variable "aks_vm_size" {
  type        = string
  description = "Linux amd64 VM size supported by AKS system pools in the selected region."
  default     = "Standard_D4s_v5"
  nullable    = false
}

variable "aks_os_disk_size_gb" {
  type        = number
  description = "OS disk size per node in GiB. Leave null for the AKS default for the VM size."
  default     = null
}

variable "existing_postgres" {
  description = "For a new stack, reuse a customer-managed PostgreSQL server. Supply host and application username, optionally port and database. Omit to create a private Flexible Server. Never include a password."
  type        = map(string)
  default     = null

  # A map lets us reject password fields and typos instead of silently discarding them.
  validation {
    condition = var.existing_postgres == null ? true : (
      length(setsubtract(keys(var.existing_postgres), ["host", "username", "database", "port"])) == 0 &&
      can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.existing_postgres.host)) &&
      try(length(var.existing_postgres.host) <= 253, false) &&
      can(regex("^[A-Za-z_][A-Za-z0-9_@.$-]{0,127}$", var.existing_postgres.username)) &&
      can(regex("^[A-Za-z_][A-Za-z0-9_$-]{0,62}$", lookup(var.existing_postgres, "database", "featbit"))) &&
      can(regex("^([1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])$", lookup(var.existing_postgres, "port", "5432")))
    )
    error_message = "Use only a lowercase host without scheme or port, username, optional database (default featbit) and integer port (1–65535, default 5432). Enter the password only in Marketplace."
  }
}

variable "postgres_sku_name" {
  type        = string
  description = "Azure Database for PostgreSQL Flexible Server compute SKU. Ignored for existing_postgres."
  default     = "B_Standard_B1ms"
  nullable    = false
}

variable "postgres_storage_mb" {
  type        = number
  description = "PostgreSQL Flexible Server storage in MiB (32768 is 32 GiB). Ignored for existing_postgres."
  default     = 32768
  nullable    = false
}

variable "enable_redis" {
  type        = bool
  description = "Standard topology with Managed Redis. Set false for PostgreSQL-only Standalone."
  default     = true
}

variable "redis_sku_name" {
  type        = string
  description = "Managed Redis SKU supporting NoCluster without high availability. Ignored when Redis is disabled."
  default     = "Balanced_B0"
  nullable    = false
}
