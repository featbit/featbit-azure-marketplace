# All tests use mock providers and plan only. The sample zone already exists.
mock_provider "azurerm" {
  mock_data "azurerm_dns_zone" {
    defaults = {
      id = "/subscriptions/66666666-7777-8888-9999-000000000000/resourceGroups/rg-dns/providers/Microsoft.Network/dnsZones/example.com"
    }
  }
}
mock_provider "random" {}

variables {
  existing_postgres        = null
  postgres_peering         = null
  enable_redis             = true
  tenant_id                = "11111111-2222-3333-4444-555555555555"
  subscription_id          = "66666666-7777-8888-9999-000000000000"
  restrict_aks_api_access  = true
  operator_ipv4            = "192.0.2.14"
  ingress_mode             = "private"
  azure_dns_zone           = { name = "example.com", resource_group_name = "rg-dns" }
  manage_azure_dns_records = false
  enable_azure_dns_tls     = false
  enable_cloudflare_tls    = false
  ingress_hostnames = {
    ui   = "example.com"
    api  = "api.example.com"
    eval = "flags.eu.example.com"
  }
}

run "zone_input_alone_does_nothing" {
  command = plan
  assert {
    condition = (
      !output.environment.azure_dns_tls_enabled &&
      output.azure_dns_tls == null &&
      length(data.azurerm_dns_zone.public) == 0 &&
      length(azurerm_dns_a_record.ingress) == 0 &&
      length(azurerm_user_assigned_identity.cert_manager) == 0 &&
      length(azurerm_federated_identity_credential.cert_manager) == 0 &&
      length(azurerm_role_assignment.cert_manager) == 0
    )
    error_message = "Providing a zone must not opt in to Terraform-managed records or TLS."
  }
}

run "dns_only_skips_private_ui_and_api" {
  command = plan
  variables {
    ingress_mode             = "public_els"
    manage_azure_dns_records = true
    ingress_hostnames = {
      ui   = "ui.featbit.test"
      api  = "api.featbit.test"
      eval = "flags.eu.example.com"
    }
  }
  assert {
    condition = (
      { for k, r in azurerm_dns_a_record.ingress : k => r.name } == { eval = "flags.eu" } &&
      azurerm_dns_a_record.ingress["eval"].zone_name == "example.com" &&
      length(azurerm_private_dns_a_record.ingress) == 3
    )
    error_message = "Azure DNS must publish only ELS when UI and API use private zones."
  }
}

run "dns_only_skips_private_ui" {
  command = plan
  variables {
    ingress_mode             = "public_api_els"
    manage_azure_dns_records = true
    ingress_hostnames = {
      ui   = "ui.featbit.test"
      api  = "api.example.com"
      eval = "flags.eu.example.com"
    }
  }
  assert {
    condition = (
      !output.environment.azure_dns_tls_enabled && output.azure_dns_tls == null &&
      { for k, r in azurerm_dns_a_record.ingress : k => r.name } == { api = "api", eval = "flags.eu" } &&
      alltrue([for r in azurerm_dns_a_record.ingress : r.zone_name == "example.com" && r.resource_group_name == "rg-dns"]) &&
      length(azurerm_private_dns_a_record.ingress) == 3 &&
      length(azurerm_user_assigned_identity.cert_manager) == 0
    )
    error_message = "BYO TLS with Azure DNS should publish only API and ELS under their correct relative names."
  }
}

run "tls_before_publication" {
  command = plan
  variables { enable_azure_dns_tls = true }
  assert {
    condition = (
      length(azurerm_public_ip.ingress) == 0 &&
      length(azurerm_dns_a_record.ingress) == 0 &&
      output.environment.azure_dns_tls_enabled &&
      azurerm_kubernetes_cluster.test.oidc_issuer_enabled &&
      azurerm_kubernetes_cluster.test.workload_identity_enabled &&
      length(azurerm_user_assigned_identity.cert_manager) == 1 &&
      azurerm_role_assignment.cert_manager[0].scope == data.azurerm_dns_zone.public[0].id &&
      azurerm_role_assignment.cert_manager[0].role_definition_name == "DNS Zone Contributor" &&
      azurerm_federated_identity_credential.cert_manager[0].subject == "system:serviceaccount:cert-manager:cert-manager" &&
      one(azurerm_federated_identity_credential.cert_manager[0].audience) == "api://AzureADTokenExchange"
    )
    error_message = "Private TLS must federate only the cert-manager service account with zone-scoped access."
  }

  # The managed identity's client ID is computed only after apply. Check its
  # keys in the plan alongside the known tenant, account and pod metadata.
  assert {
    condition = (
      output.cloudflare_tls == null &&
      output.azure_dns_tls.helm_values.crds.enabled &&
      output.azure_dns_tls.helm_values.serviceAccount.name == "cert-manager" &&
      output.azure_dns_tls.helm_values.serviceAccount.annotations["azure.workload.identity/tenant-id"] == var.tenant_id &&
      contains(keys(output.azure_dns_tls.helm_values.serviceAccount.annotations), "azure.workload.identity/client-id") &&
      output.azure_dns_tls.helm_values.podLabels["azure.workload.identity/use"] == "true" &&
      output.azure_dns_tls.helm_values.podLabels["featbit.co/managed-by"] == "azure-dns-tls" &&
      contains(keys(output.azure_dns_tls.helm_values.podLabels), "featbit.co/azure-client-id") &&
      output.azure_dns_tls.helm_values.dns01RecursiveNameserversOnly &&
      length(output.azure_dns_tls.helm_values.dns01RecursiveNameservers) > 0
    )
    error_message = "The Helm values must configure Workload Identity on the cert-manager service account and pods and use recursive DNS self-checks."
  }

  assert {
    condition = (
      output.azure_dns_tls.issuer.apiVersion == "cert-manager.io/v1" &&
      output.azure_dns_tls.issuer.kind == "ClusterIssuer" &&
      output.azure_dns_tls.issuer.metadata.name == "featbit-azure-letsencrypt" &&
      output.azure_dns_tls.issuer.spec.acme.server == "https://acme-v02.api.letsencrypt.org/directory" &&
      length(output.azure_dns_tls.issuer.spec.acme.solvers) == 1 &&
      alltrue([for solver in output.azure_dns_tls.issuer.spec.acme.solvers :
        toset(solver.selector.dnsNames) == toset(values(var.ingress_hostnames)) &&
        toset(keys(solver.dns01)) == toset(["azureDNS"]) &&
        solver.dns01.azureDNS.environment == "AzurePublicCloud" &&
        solver.dns01.azureDNS.subscriptionID == var.subscription_id &&
        solver.dns01.azureDNS.hostedZoneName == var.azure_dns_zone.name &&
        solver.dns01.azureDNS.resourceGroupName == var.azure_dns_zone.resource_group_name &&
        contains(keys(solver.dns01.azureDNS.managedIdentity), "clientID")
      ])
    )
    error_message = "One Azure DNS-01 solver must target the existing public zone and exactly the three FeatBit hosts using the managed identity."
  }

  assert {
    condition = (
      alltrue([for cert in output.azure_dns_tls.certificates :
        cert.apiVersion == "cert-manager.io/v1" && cert.kind == "Certificate" &&
        cert.metadata.namespace == "featbit" && cert.metadata.name == cert.spec.secretName &&
        cert.spec.issuerRef.kind == output.azure_dns_tls.issuer.kind &&
        cert.spec.issuerRef.name == output.azure_dns_tls.issuer.metadata.name &&
        cert.spec.secretTemplate.labels["featbit.co/managed-by"] == "azure-dns-tls" &&
        cert.spec.privateKey.rotationPolicy == "Always"
      ]) &&
      { for cert in output.azure_dns_tls.certificates : cert.spec.secretName => one(cert.spec.dnsNames) } == {
        "featbit-ui-tls"  = var.ingress_hostnames.ui
        "featbit-api-tls" = var.ingress_hostnames.api
        "featbit-els-tls" = var.ingress_hostnames.eval
      }
    )
    error_message = "The FeatBit TLS Secrets must use the matching UI, API and ELS hostnames and the Azure ClusterIssuer."
  }
}

run "public_els_with_private_ui_and_api_tls" {
  command = plan
  variables {
    ingress_mode             = "public_els"
    manage_azure_dns_records = true
    enable_azure_dns_tls     = true
  }
  assert {
    condition = (
      { for k, r in azurerm_dns_a_record.ingress : k => r.name } == { eval = "flags.eu" } &&
      toset([for c in output.azure_dns_tls.certificates : one(c.spec.dnsNames)]) == toset(values(var.ingress_hostnames))
    )
    error_message = "Private UI and API must receive TLS certificates without public A records."
  }
}

run "public_api_els_with_private_ui_tls" {
  command = plan
  variables {
    ingress_mode             = "public_api_els"
    manage_azure_dns_records = true
    enable_azure_dns_tls     = true
  }
  assert {
    condition = (
      { for k, r in azurerm_dns_a_record.ingress : k => r.name } == { api = "api", eval = "flags.eu" } &&
      length(azurerm_private_dns_a_record.ingress) == 3 &&
      toset([for c in output.azure_dns_tls.certificates : one(c.spec.dnsNames)]) == toset(values(var.ingress_hostnames))
    )
    error_message = "All services need TLS, but only API and ELS should receive public records."
  }
}

run "tls_and_records_including_apex" {
  command = plan
  variables {
    ingress_mode             = "public_all"
    manage_azure_dns_records = true
    enable_azure_dns_tls     = true
  }
  assert {
    condition = (
      output.environment.azure_dns_tls_enabled && length(output.azure_dns_tls.certificates) == 3 &&
      length(data.azurerm_dns_zone.public) == 1 &&
      length(azurerm_dns_a_record.ingress) == 3 &&
      azurerm_dns_a_record.ingress["ui"].name == "@" &&
      length(azurerm_private_dns_a_record.ingress) == 3
    )
    error_message = "Public UI at the zone apex must use @ and retain private DNS."
  }
}

run "reject_missing_zone" {
  command = plan
  variables {
    azure_dns_zone       = null
    enable_azure_dns_tls = true
  }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_missing_custom_hostnames" {
  command = plan
  variables {
    ingress_hostnames    = null
    enable_azure_dns_tls = true
  }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_missing_zone_for_records" {
  command = plan
  variables {
    ingress_mode             = "public_all"
    azure_dns_zone           = null
    manage_azure_dns_records = true
  }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_private_a_records" {
  command = plan
  variables { manage_azure_dns_records = true }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_outside_zone_lookalike" {
  command = plan
  variables {
    ingress_mode             = "public_api_els"
    manage_azure_dns_records = true
    ingress_hostnames = {
      ui   = "ui.example.com"
      api  = "api.badexample.com"
      eval = "els.example.com"
    }
  }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_private_ui_outside_certificate_zone" {
  command = plan
  variables {
    ingress_mode         = "public_api_els"
    enable_azure_dns_tls = true
    ingress_hostnames = {
      ui   = "ui.featbit.test"
      api  = "api.example.com"
      eval = "els.example.com"
    }
  }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_two_tls_solvers" {
  command = plan
  variables {
    enable_cloudflare_tls = true
    enable_azure_dns_tls  = true
  }
  expect_failures = [data.azurerm_dns_zone.public]
}

run "reject_local_zone" {
  command = plan
  variables { azure_dns_zone = { name = "featbit.test", resource_group_name = "rg-dns" } }
  expect_failures = [var.azure_dns_zone]
}

run "reject_wildcard_zone" {
  command = plan
  variables { azure_dns_zone = { name = "*.example.com", resource_group_name = "rg-dns" } }
  expect_failures = [var.azure_dns_zone]
}
