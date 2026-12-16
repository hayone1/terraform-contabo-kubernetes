# The Contabo load balancer in front of the Gateway, and the optional Contabo
# cloud controller manager for Services of type LoadBalancer. The Contabo load
# balancer is part of Contabo Labs and is not stable.

locals {
  load_balancer_enabled = var.load_balancer.enabled

  # The load balancer passes the TLS connections on port 443 to Envoy on the
  # ingress nodes. Envoy keeps the wildcard certificate of the Gateway.
  load_balancer_servers = local.load_balancer_enabled ? [for key in local.ingress_keys : local.public_ipv4[key]] : []

  # external-dns points the names of the routes to these addresses.
  gateway_dns_targets = (
    local.load_balancer_enabled && var.load_balancer.point_dns
    ? [contabo_load_balancer.ingress[0].ipv4]
    : local.ingress_public_ipv4
  )

  contabo_ccm_enabled = var.contabo_ccm.enabled
}

resource "contabo_load_balancer" "ingress" {
  count = local.load_balancer_enabled ? 1 : 0

  name                   = coalesce(var.load_balancer.name, var.cluster_name)
  region                 = "EU"
  protocol               = "TLS"
  port                   = 443
  algorithm              = var.load_balancer.algorithm
  accept_labs_conditions = var.load_balancer.accept_labs_conditions
  cancel_on_destroy      = var.load_balancer.cancel_on_destroy

  dynamic "server" {
    for_each = toset(local.load_balancer_servers)
    content {
      ip   = server.value
      port = 443
    }
  }

  lifecycle {
    precondition {
      condition     = var.gateway_api.enabled
      error_message = "load_balancer sends the traffic to the Gateway on port 443, so it needs gateway_api.enabled = true."
    }
    precondition {
      condition     = length(local.ingress_keys) <= 10
      error_message = "The Contabo load balancer accepts 10 servers at most, but the cluster has ${length(local.ingress_keys)} ingress nodes."
    }
  }
}

data "helm_template" "contabo_ccm" {
  count = local.contabo_ccm_enabled ? 1 : 0

  name         = "contabo-ccm"
  namespace    = "kube-system"
  repository   = "oci://ghcr.io/hayone1/charts"
  chart        = "contabo-cloud-controller-manager"
  version      = var.contabo_ccm.chart_version
  kube_version = var.kubernetes_version

  values = [
    yamlencode({
      clusterName = var.cluster_name
      # The Talos cloud controller manager initializes the nodes, and the node
      # IPAM of Cilium can serve Services without a class. The Contabo
      # controller only manages Services with the class
      # contabo.com/load-balancer.
      controllers  = ["contabo-load-balancer"]
      credentials  = { existingSecret = "contabo-ccm-credentials" }
      loadBalancer = { acceptLabsConditions = var.contabo_ccm.accept_labs_conditions }
    }),
    yamlencode(var.contabo_ccm.helm_values),
  ]
}

locals {
  contabo_ccm_manifest = local.contabo_ccm_enabled ? join("\n---\n", concat(
    [yamlencode({
      apiVersion = "v1"
      kind       = "Secret"
      metadata   = { name = "contabo-ccm-credentials", namespace = "kube-system" }
      type       = "Opaque"
      stringData = var.contabo_ccm_credentials == null ? {} : {
        "client-id"     = var.contabo_ccm_credentials.client_id
        "client-secret" = var.contabo_ccm_credentials.client_secret
        "api-user"      = var.contabo_ccm_credentials.api_user
        "api-password"  = var.contabo_ccm_credentials.api_password
      }
    })],
    [for document in split("\n---\n", data.helm_template.contabo_ccm[0].manifest) : document if !strcontains(document, "helm.sh/hook")],
  )) : ""
}
