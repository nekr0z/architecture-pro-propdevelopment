#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
k=(kubectl --kubeconfig="$HOME/.kube/prop-security/admin.conf" --context=prop-security)

expect_gatekeeper() {
    local rule=$1 reason=$2 reply
    if reply=$("${k[@]}" create --dry-run=server -f - 2>&1); then
        echo "Ошибка. Gatekeeper пропустил нарушение $reason" >&2
        exit 1
    fi
    if [[ $reply != *'webhook "validation.gatekeeper.sh" denied'* ||
          $reply != *"[$rule]"* || $reply != *"$reason"* ]]; then
        echo "$reply" >&2
        exit 1
    fi
    echo "Gatekeeper отклонил под по правилу $rule ($reason)"
}

# PSA разрешает запись в корневую ФС. Проверяем дополнительный запрет в audit-zone.
safe=$("${k[@]}" create --dry-run=client -f secure-manifests/01-secure.yaml -o json)
jq '.metadata.name = "check-readonly" | .spec.containers[0].securityContext.readOnlyRootFilesystem = false' \
    <<< "$safe" | expect_gatekeeper nonroot-readonly 'readOnlyRootFilesystem=true'
jq '.metadata.name = "check-missing-readonly" | del(.spec.containers[0].securityContext.readOnlyRootFilesystem)' \
    <<< "$safe" | expect_gatekeeper nonroot-readonly 'readOnlyRootFilesystem=true'

# Временное пространство с теми же правилами Gatekeeper отделяет его от PSA restricted.
probe=$("${k[@]}" create -f - -o jsonpath='{.metadata.name}' <<'EOF'
apiVersion: v1
kind: Namespace
metadata:
  generateName: gatekeeper-check-
  labels:
    container-policy: audit-zone
EOF
)
trap '"${k[@]}" delete namespace "$probe" --wait=false' EXIT
# Контроллер создаёт ServiceAccount асинхронно.
for ((i = 0; i < 30; i++)); do
    account=$("${k[@]}" -n "$probe" get serviceaccount default --ignore-not-found -o name)
    [[ -n "$account" ]] && break
    sleep 1
done
[[ -n "$account" ]] || { echo "Не создан ServiceAccount в $probe" >&2; exit 1; }

in_probe() {
    sed "s/^  namespace: audit-zone$/  namespace: $probe/" "$1"
}

in_probe insecure-manifests/01-privileged-pod.yaml | expect_gatekeeper no-privileged 'privileged=true'
in_probe insecure-manifests/02-hostpath-pod.yaml | expect_gatekeeper no-hostpath 'hostPath'
in_probe insecure-manifests/03-root-user-pod.yaml | expect_gatekeeper nonroot-readonly 'runAsUser=0'
jq --arg ns "$probe" '.metadata.namespace = $ns | del(.spec.securityContext.runAsNonRoot)' \
    <<< "$safe" | expect_gatekeeper nonroot-readonly 'runAsNonRoot=true'
# Контейнер не должен отключать runAsNonRoot, заданный для всего пода.
jq --arg ns "$probe" '.metadata.namespace = $ns | .spec.containers[0].securityContext.runAsNonRoot = false' \
    <<< "$safe" | expect_gatekeeper nonroot-readonly 'runAsNonRoot=true'

"${k[@]}" wait --for=condition=Ready -f secure-manifests/ --timeout=120s
"${k[@]}" wait --for=jsonpath='{.status.auditTimestamp}' -f gatekeeper/constraints/ --timeout=120s
"${k[@]}" get -f gatekeeper/constraints/ -o json | jq -e '
    (.items | length) == 3 and
    all(.items[]; .spec.enforcementAction == "deny" and .status.totalViolations == 0)
' >/dev/null || { echo "Проверьте режим и нарушения в статусе ограничений Gatekeeper." >&2; exit 1; }
"${k[@]}" get -f gatekeeper/constraints/
