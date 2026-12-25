#!/usr/bin/env bash
# Tests the health check of scripts/talos-ops.sh with fake versions of
# talosctl and kubectl. The test needs no cluster. "talosctl health" fails for
# a node that is not in its lists, so the script must add the nodes of the
# cluster autoscaler, and must read them again when they change.
set -euo pipefail

script=$(cd "$(dirname "$0")/../.." && pwd)/scripts/talos-ops.sh
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/bin"

cat >"$dir/bin/talosctl" <<'EOF'
#!/usr/bin/env bash
[ -s "$TALOSCONFIG" ] || { echo "the talosconfig is gone" >&2; exit 1; }
case " $* " in
  *" kubeconfig "*) echo fake ;;
  *" health "*)
    workers=""
    while [ $# -gt 0 ]; do
      if [ "$1" = --worker-nodes ]; then workers=$2; fi
      shift
    done
    echo "health $workers" >>"$DIR/calls"
    [ "$workers" = "$(cat "$DIR/healthy")" ]
    ;;
  *" upgrade-k8s "*) echo upgrade-k8s >>"$DIR/calls" ;;
esac
EOF

# Each call returns the next line of the file "nodes". A space separates the
# nodes. The last line stays.
cat >"$dir/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
[ "$(head -n 1 "$DIR/nodes")" != error ] || exit 1
head -n 1 "$DIR/nodes" | tr ' ' '\n'
if [ "$(wc -l <"$DIR/nodes")" -gt 1 ]; then
  tail -n +2 "$DIR/nodes" >"$DIR/rest"
  mv "$DIR/rest" "$DIR/nodes"
fi
EOF
chmod +x "$dir/bin/talosctl" "$dir/bin/kubectl"

export DIR=$dir PATH="$dir/bin:$PATH"
export TALOSCONFIG_CONTENT=fake BOOTSTRAP_NODE=203.0.113.1 CONTROL_PLANE_NODES=10.0.4.1
export KUBERNETES_API_URL=https://203.0.113.1:6443 KUBERNETES_VERSION=1.36.6 TALOS_VERSION=v1.14.5
export KUBERNETES_API_HOSTS="203.0.113.1 203.0.113.1"

# check <name> <Terraform workers> <lines of kubectl> <healthy workers> <expected calls>
check() {
  : >"$dir/calls"
  printf '%b\n' "$3" >"$dir/nodes"
  echo "$4" >"$dir/healthy"
  local addresses="controlplane 203.0.113.1 10.0.4.1" worker status=0
  for worker in ${2//,/ }; do
    addresses+=$'\n'"worker 203.0.113.9 $worker"
  done
  WORKER_NODES=$2 NODE_ADDRESSES=$addresses bash "$script" upgrade-kubernetes >"$dir/output" 2>&1 || status=$?
  local calls
  calls=$(paste -sd';' "$dir/calls")
  if [ "$calls" != "$5" ]; then
    printf 'FAILED: %s\n  want %s\n  got  %s (exit %s)\n' "$1" "$5" "$calls" "$status"
    cat "$dir/output"
    exit 1
  fi
  echo "passed: $1"
}

check "no autoscaler" 10.0.4.2 "" 10.0.4.2 "health 10.0.4.2;upgrade-k8s"
check "no worker at all" "" "" "" "health ;upgrade-k8s"
check "only autoscaler nodes" "" "10.0.4.8 10.0.4.9" 10.0.4.8,10.0.4.9 "health 10.0.4.8,10.0.4.9;upgrade-k8s"
check "both kinds of nodes" 10.0.4.2 10.0.4.8 10.0.4.2,10.0.4.8 "health 10.0.4.2,10.0.4.8;upgrade-k8s"
check "the autoscaler removes a node during the check" 10.0.4.2 "10.0.4.8\n" 10.0.4.2 "health 10.0.4.2,10.0.4.8;health 10.0.4.2;upgrade-k8s"
check "the Kubernetes API does not answer" 10.0.4.2 error 10.0.4.2 "health 10.0.4.2;upgrade-k8s"
check "a broken cluster stops the upgrade" 10.0.4.2 "" never "health 10.0.4.2;health 10.0.4.2;health 10.0.4.2;health 10.0.4.2"
