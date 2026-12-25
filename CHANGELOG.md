# Changelog

## v0.3.0 (not released yet)

This release adds the cluster autoscaler. The autoscaler is off by default.

- The new input `autoscaler` installs the Kubernetes Cluster Autoscaler with the Contabo provider of `contabo-cloud-controller-manager` v0.2.0. The autoscaler adds worker nodes when pods do not fit, and removes the nodes when the cluster does not need the nodes any more. The autoscaler erases and cancels a released server, and uses the server again until the end of the paid month. The autoscaler buys servers only with `orders.enabled = true`.
- The new input `autoscaler_credentials` holds the Contabo API credentials of the autoscaler. Without this input, the autoscaler uses `contabo_ccm_credentials`.
- With the autoscaler, the nodes in an existing private network trust the whole network instead of only the addresses of the other nodes. Without the autoscaler, nothing changes.
- The health checks before and after an upgrade now know the nodes of the autoscaler. The checks read these nodes from Kubernetes with `kubectl`. Without this change, `talosctl health` stopped every upgrade with the error `unexpected nodes with IPs`.

## v0.2.2 (2026-12-21)

- New dedicated servers (VDS, the products `V8`, `V9`, `V10`, `V11` and `V16`) now order the VDS private networking add-on `1489`. Before this release, the module ordered the Cloud VPS add-on `1477` for every new instance. Contabo drops an add-on id of the wrong product family without an error. A test showed this with the VDS id on a Cloud VPS. A new VDS therefore probably got no private networking and could not join the private network of the cluster. Cloud VPS instances still get `1477`. Adopted instances are not affected, because the module orders no add-on for them.

## v0.2.1 (2026-12-17)

- The README warns that `load_balancer.point_dns = true` also moves a name that an HTTPRoute shares with a LoadBalancer Service. The other ports of the Service then stop working. A first production test lost the mail ports of a mail server in this way. The cause of the production problem was the old annotation prefix `external-dns.alpha.kubernetes.io/`, which external-dns v0.22.0 and later ignore.
- The new README section "Run a mail server next to the load balancer" shows how a mail server keeps its name on the ingress nodes while the other names use the load balancer. The section also explains why the record should hold every ingress node: the Contabo name servers answer with a TTL of 3600 seconds, also when the API stores a shorter TTL.

## v0.2.0 (2026-12-16)

This release adds the Contabo load balancer. **The load balancer is not stable.** The Contabo load balancer is part of Contabo Labs. Contabo can change the load balancer or its API at any time, and Contabo gives no SLA. Both new settings are off by default.

- The new input `load_balancer` puts a Contabo load balancer in front of the Gateway. The load balancer passes the TLS connections on port 443 to Envoy on the ingress nodes, and the module keeps the servers of the load balancer equal to the ingress nodes. With `point_dns = true`, external-dns points the names of the routes to the load balancer. The load balancer has no port 80, so plain HTTP does not work through the load balancer. During the Labs phase, an account can have only 1 load balancer, so the README explains how to import an existing load balancer. A destroy keeps the load balancer by default, because a cancelled load balancer blocks a new load balancer for about 1 month.
- The new input `contabo_ccm` installs the [Contabo cloud controller manager](https://github.com/hayone1/contabo-cloud-controller-manager). The controller creates a Contabo load balancer for every Service with the class `contabo.com/load-balancer`. The controller needs the new input `contabo_ccm_credentials`.
- The new output `load_balancer` shows the id, the address, the status and the cancel date of the load balancer.
- The module needs the provider `hayone1/contabo` 0.4.0 or newer, because 0.4.0 adds the resource `contabo_load_balancer`.

## v0.1.1 (2026-11-09)

Two fixes for the first build of a cluster with the Gateway API and cert-manager, and for clusters in an existing private network. Both problems showed up in the first production build with this module.

- The cert-manager.io resources (the ClusterIssuers, the wildcard Certificate of the Gateway and the Certificates of the Contabo webhook) moved into the new inline manifest `zz-cert-manager-resources`. Talos applies the inline manifests in the order of their names, and Talos stops at the first error. On a new cluster, the cert-manager webhook cannot answer yet, so a Certificate in the manifest `cert-manager` blocked every later manifest. The blocked manifests included the Talos cloud controller manager, which removes the taint `node.cloudprovider.kubernetes.io/uninitialized`. No pod could start, also not the webhook, and the first apply timed out. Talos now applies the cert-manager.io resources last.
- In an existing private network (`private_network.existing_id`), the open rules of the Talos host firewall (for example the Talos API with `talos_api_cidrs = ["0.0.0.0/0"]`) excluded the private network with `except`. Talos applies an `except` to every subnet of a rule, so the nodes lost access to the Talos API of the other nodes. `talosctl health` timed out, and the cloud controller manager could not initialize the workers. The excluded 0.0.0.0/0 now has its own rule `<name>-any`, and the nodes keep their own rule. An existing cluster gets the new rules with the next apply, without a restart.

## v0.1.0 (2026-11-07)

The first release.

- Kubernetes clusters on Contabo Cloud VPS and VDS with Talos Linux: new or adopted instances, control plane and worker pools, a private network, the Contabo firewall and the Talos host firewall.
- Cilium with WireGuard, the Talos cloud controller manager, metrics-server, and upgrades of Talos and Kubernetes one node after the other.
- Graceful node removal before a reinstall, a replaced instance or a destroy.
- Optional: Longhorn (also the V2 Data Engine, a technical preview of Longhorn), the Gateway API with cert-manager and external-dns, admin access through Tailscale or Headscale, backups of etcd and Longhorn into Contabo object storage, and workload identity (`modules/workload-identity`).
- Examples: `minimal`, `adopt-prepaid`, `tailscale-admin`, `headscale-admin`, `longhorn-v2`, `headlamp-entra-login`, `rancher-entra-login`.
