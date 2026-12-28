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

variable "operator_ipv4" {
  type        = string
  description = "Public IPv4 address of the operator's egress. AKS authorizes this single address."
  validation {
    condition     = can(cidrnetmask("${var.operator_ipv4}/32")) && var.operator_ipv4 != "0.0.0.0"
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

variable "enable_redis" {
  type        = bool
  description = "Standard topology with Managed Redis. Set false for PostgreSQL-only Standalone."
  default     = true
}
