#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
k=(kubectl --kubeconfig="$HOME/.kube/prop-security/admin.conf" --context=prop-security)

expect_restricted() {
    local file=$1 reason=$2 reply
    if reply=$("${k[@]}" create --dry-run=server -f "$file" 2>&1); then
        echo "Ошибка. Pod Security Admission пропустил $file" >&2
        exit 1
    fi
    if [[ $reply != *'violates PodSecurity "restricted:'* || $reply != *"$reason"* ]]; then
        echo "$reply" >&2
        exit 1
    fi
    echo "PSA отклонил $file ($reason)"
}

expect_restricted insecure-manifests/01-privileged-pod.yaml 'privileged=true'
expect_restricted insecure-manifests/02-hostpath-pod.yaml 'hostPath'
expect_restricted insecure-manifests/03-root-user-pod.yaml 'runAsUser=0'

# Новые имена позволяют повторить проверку, когда исправленные поды уже запущены.
for file in secure-manifests/*.yaml; do
    sed 's/^  name: pod-secure-/  name: check-secure-/' "$file" |
        "${k[@]}" create --dry-run=server -f -
done

unexpected=$("${k[@]}" get -f insecure-manifests/ --ignore-not-found -o name)
if [[ -n $unexpected ]]; then
    echo "В audit-zone найдены небезопасные поды: $unexpected" >&2
    exit 1
fi
echo "Все три небезопасных пода отклонены, все три исправленных прошли проверку."
