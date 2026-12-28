#!/usr/bin/env bash
set -euo pipefail
umask 077

lab="$HOME/.kube/prop-rbac"
admin=(kubectl --kubeconfig="$lab/admin.conf" --context=prop-rbac)
mkdir -p "$lab/users"
tmp=$(mktemp -d "$lab/users/.issue.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

# В пользовательский kubeconfig переносим только адрес API и открытый сертификат CA.
server=$("${admin[@]}" config view --minify -o jsonpath='{.clusters[0].cluster.server}')
"${admin[@]}" config view --minify --flatten --raw \
    -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$tmp/ca.crt"

create_user() {
    local name=$1 group=$2 namespace=$3 csr
    local config="$lab/users/$name.conf"
    local client=(kubectl --kubeconfig="$tmp/$name.conf")

    openssl genrsa -out "$tmp/client.key" 2048
    openssl req -new -key "$tmp/client.key" -subj "/CN=$name/O=$group" -out "$tmp/client.csr"

    # Одобряем только что созданный запрос с уникальным именем.
    csr=$("${admin[@]}" create -f - -o jsonpath='{.metadata.name}' <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  generateName: pd-$name-
spec:
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages: ["client auth"]
  request: $(base64 < "$tmp/client.csr" | tr -d '\n')
EOF
    )
    "${admin[@]}" certificate approve "$csr"
    "${admin[@]}" wait --for='jsonpath={.status.certificate}' --timeout=45s "csr/$csr"
    "${admin[@]}" get csr "$csr" -o jsonpath='{.status.certificate}' | base64 -d > "$tmp/client.crt"

    "${client[@]}" config set-cluster prop-rbac --server="$server" \
        --certificate-authority="$tmp/ca.crt" --embed-certs=true
    "${client[@]}" config set-credentials "$name" --client-key="$tmp/client.key" \
        --client-certificate="$tmp/client.crt" --embed-certs=true
    "${client[@]}" config set-context prop-rbac --cluster=prop-rbac --user="$name" --namespace="$namespace"
    "${client[@]}" config use-context prop-rbac
    mv "$tmp/$name.conf" "$config"
}

for domain in sales housing finance data; do
    create_user "$domain-dev" "pd-$domain-viewers" "pd-$domain"
    create_user "$domain-ops" "pd-$domain-ops" "pd-$domain"
done
create_user platform-ops pd-platform-ops default
create_user security-officer pd-security pd-housing
