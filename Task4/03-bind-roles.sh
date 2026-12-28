#!/usr/bin/env bash
set -euo pipefail

admin=(kubectl --kubeconfig="$HOME/.kube/prop-rbac/admin.conf" --context=prop-rbac)

apply_binding() {
    "${admin[@]}" create "$@" --dry-run=client -o yaml | "${admin[@]}" apply -f -
}

readers=(--group=pd-platform-ops)
for domain in sales housing finance data; do
    ns="pd-$domain"
    readers+=("--group=$ns-viewers" "--group=$ns-ops")

    apply_binding rolebinding pd-workload-viewer --namespace="$ns" \
        --clusterrole=pd-workload-viewer --group="$ns-viewers" --group="$ns-ops"
    apply_binding rolebinding pd-quota-manager --namespace="$ns" \
        --clusterrole=pd-quota-manager --group="$ns-ops"
done

apply_binding clusterrolebinding pd-cluster-viewer \
    --clusterrole=pd-cluster-viewer "${readers[@]}"
apply_binding clusterrolebinding pd-scheduling-manager \
    --clusterrole=pd-scheduling-manager --group=pd-platform-ops

apply_binding rolebinding pd-secret-reader --namespace=pd-housing \
    --role=pd-secret-reader --group=pd-security
