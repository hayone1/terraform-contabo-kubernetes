# The cluster autoscaler (chart contabo-cluster-autoscaler). The autoscaler
# adds and removes worker nodes that Terraform does not know. The module only
# prepares what these nodes need: a firewall, a worker configuration and the
# access of the existing nodes.

locals {
  autoscaler_enabled   = var.autoscaler.enabled
  autoscaler_namespace = "contabo-autoscaler"

  # The settings of a worker node that do not belong to one single node. The
  # autoscaler adds the host name, the addresses, the labels and the taints.
  autoscaler_patches = concat(
    [
      yamlencode({ cluster = { externalCloudProvider = { enabled = true } } }),
      yamlencode({
        apiVersion  = "v1alpha1"
        kind        = "ResolverConfig"
        nameservers = [for address in var.talos.nameservers : { address = address }]
      }),
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "KubeNodeConfig"
        nodeIP     = { validSubnets = [local.private_network_cidr] }
      }),
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "KubeletConfig"
        config     = { serverTLSBootstrap = true }
      }),
      yamlencode({
        apiVersion     = "v1alpha1"
        kind           = "KubeNetworkConfig"
        podSubnets     = [var.kubernetes_network.pod_subnet]
        serviceSubnets = [var.kubernetes_network.service_subnet]
      }),
      yamlencode({ apiVersion = "v1alpha1", kind = "NetworkDefaultActionConfig", ingress = "block" }),
    ],
    local.firewall_patches[local.autoscaler_rule_set],
    var.talos.discovery_service ? [] : [
      yamlencode({ apiVersion = "v1alpha1", kind = "DiscoveryServiceConfig", name = "default", "$patch" = "delete" }),
    ],
    var.talos.worker_config_patches,
    var.autoscaler.config_patches,
  )

  # The value has a character that no node key can have.
  autoscaler_rule_set = "_autoscaler"

  # config.yaml of the autoscaler. docs/autoscaler.md in the repository of the
  # chart describes every setting.
  autoscaler_config = {
    cluster          = var.cluster_name
    region           = var.region
    privateNetworkId = tonumber(local.private_network_id)
    firewallId       = local.autoscaler_enabled ? contabo_firewall.autoscaler[0].id : ""
    dryRun           = var.autoscaler.dry_run
    nodeGroups = [for group in var.autoscaler.node_groups : {
      name      = group.name
      productId = group.product_id
      minSize   = group.min_size
      maxSize   = group.max_size
      capacity  = group.capacity
      reserved  = group.reserved
      labels    = group.labels
      taints = [for key, taint in group.taints : merge(
        { key = key, effect = element(split(":", taint), length(split(":", taint)) - 1) },
        length(split(":", taint)) > 1 ? { value = split(":", taint)[0] } : {},
      )]
    }]
    pool = {
      maxServers       = var.autoscaler.max_pool_servers
      minRemainingTime = var.autoscaler.min_remaining_time
    }
    orders = {
      enabled   = var.autoscaler.orders.enabled
      maxPerDay = var.autoscaler.orders.max_per_day
      period    = var.autoscaler.orders.period
    }
    cancelPolicy = var.autoscaler.cancel_policy
    install = {
      imageId          = var.installer.image_id
      disk             = var.installer.disk
      talosVersion     = var.talos_version
      extensions       = var.talos.extensions
      kernelArgs       = var.talos.extra_kernel_args
      nameservers      = var.talos.nameservers
      privateInterface = var.private_network.interface
    }
  }
}

data "talos_machine_configuration" "autoscaler" {
  count = local.autoscaler_enabled ? 1 : 0

  cluster_name       = var.cluster_name
  cluster_endpoint   = local.cluster_endpoint
  machine_type       = "worker"
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version
  config_patches     = local.autoscaler_patches
  docs               = false
  examples           = false
}

# The autoscaler adds and removes the instances of this firewall. The firewall
# of the other nodes cannot serve both, because Terraform would remove every
# instance that is not in its list.
resource "contabo_firewall" "autoscaler" {
  count = local.autoscaler_enabled ? 1 : 0

  name        = "${var.cluster_name}-autoscaler"
  description = "Autoscaler nodes of the Kubernetes cluster ${var.cluster_name}. Terraform manages the rules, the autoscaler manages the instances."
  status      = "active"

  rules {
    # The autoscaler sends the Talos configuration to the public address of a
    # new node. Pods leave the cluster with the address of their node.
    # admin_access must not be here: it can be 0.0.0.0/0, and Talos accepts a
    # configuration from anyone until the node has its own. Admins reach the
    # node through the Talos API of a control plane node.
    inbound {
      display_name = "talos-api"
      protocol     = "tcp"
      dest_ports   = ["50000"]
      src_cidr {
        ipv4 = sort(distinct([for key in keys(local.nodes) : "${local.public_ipv4[key]}/32"]))
      }
    }

    inbound {
      display_name = "private-network"
      protocol     = "any"
      src_cidr {
        ipv4 = [local.private_network_cidr]
      }
    }

    inbound {
      display_name = "icmp"
      protocol     = "icmp"
      src_cidr {
        ipv4 = ["0.0.0.0/0"]
        ipv6 = ["::/0"]
      }
    }
  }

  lifecycle {
    ignore_changes = [instance_ids]
  }
}

data "helm_template" "autoscaler" {
  count = local.autoscaler_enabled ? 1 : 0

  name         = "contabo-autoscaler"
  namespace    = local.autoscaler_namespace
  repository   = "oci://ghcr.io/hayone1/charts"
  chart        = "contabo-cluster-autoscaler"
  version      = var.autoscaler.chart_version
  kube_version = var.kubernetes_version

  values = [
    yamlencode({
      fullnameOverride  = "contabo-autoscaler"
      config            = local.autoscaler_config
      credentials       = { existingSecret = "contabo-autoscaler-credentials" }
      talos             = { existingSecret = "contabo-autoscaler-talos" }
      clusterAutoscaler = { image = { tag = var.autoscaler.cluster_autoscaler_version } }
      # The autoscaler reads the Secrets only at its start.
      podAnnotations = { "checksum/secrets" = nonsensitive(sha256(local.autoscaler_secrets)) }
    }),
    yamlencode(var.autoscaler.helm_values),
  ]
}

locals {
  autoscaler_credentials = var.autoscaler_credentials == null ? var.contabo_ccm_credentials : var.autoscaler_credentials

  autoscaler_secrets = local.autoscaler_enabled ? join("\n---\n", [
    yamlencode({
      apiVersion = "v1"
      kind       = "Secret"
      metadata   = { name = "contabo-autoscaler-credentials", namespace = local.autoscaler_namespace }
      type       = "Opaque"
      stringData = local.autoscaler_credentials == null ? {} : {
        "client-id"     = local.autoscaler_credentials.client_id
        "client-secret" = local.autoscaler_credentials.client_secret
        "api-user"      = local.autoscaler_credentials.api_user
        "api-password"  = local.autoscaler_credentials.api_password
      }
    }),
    yamlencode({
      apiVersion = "v1"
      kind       = "Secret"
      metadata   = { name = "contabo-autoscaler-talos", namespace = local.autoscaler_namespace }
      type       = "Opaque"
      stringData = {
        "worker.yaml" = data.talos_machine_configuration.autoscaler[0].machine_configuration
        "talosconfig" = data.talos_client_configuration.this.talos_config
      }
    }),
  ]) : ""

  autoscaler_manifest = local.autoscaler_enabled ? join("\n---\n", [
    yamlencode({
      apiVersion = "v1"
      kind       = "Namespace"
      metadata = {
        name   = local.autoscaler_namespace
        labels = { "pod-security.kubernetes.io/enforce" = "restricted" }
      }
    }),
    local.autoscaler_secrets,
    data.helm_template.autoscaler[0].manifest,
  ]) : ""
}
