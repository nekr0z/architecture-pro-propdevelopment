#!/usr/bin/env bash
set -euo pipefail

admin=(kubectl --kubeconfig="$HOME/.kube/prop-rbac/admin.conf" --context=prop-rbac)

apply_resource() {
    "${admin[@]}" create "$@" --dry-run=client -o yaml | "${admin[@]}" apply -f -
}

for domain in sales housing finance data; do
    apply_resource namespace "pd-$domain"
done

apply_resource clusterrole pd-cluster-viewer \
    --verb=get,list,watch --resource=nodes,namespaces

# Эти два набора прав выдаём через RoleBinding только в пространстве имён команды.
apply_resource clusterrole pd-workload-viewer \
    --verb=get,list,watch --resource=pods,services,deployments.apps,replicasets.apps,statefulsets.apps
apply_resource clusterrole pd-quota-manager \
    --verb=get,list,watch,create,update,patch --resource=resourcequotas,limitranges

apply_resource clusterrole pd-scheduling-manager \
    --verb=get,list,watch,create,update,patch --resource=priorityclasses.scheduling.k8s.io

apply_resource role pd-secret-reader --namespace=pd-housing \
    --verb=get --resource=secrets --resource-name=smart-home-mtls
