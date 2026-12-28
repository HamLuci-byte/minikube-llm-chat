#!/usr/bin/env bash
# Creates the secrets that must not live in Git. Existing ones are left alone.
set -euo pipefail

context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }

kubectl get namespace monitoring >/dev/null 2>&1 || kubectl create namespace monitoring
if kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1; then
  echo "grafana-admin already exists"
else
  # Passed on stdin so the password never shows up in the process list.
  printf 'admin-user=admin\nadmin-password=%s\n' "$(openssl rand -hex 16)" |
    kubectl -n monitoring create secret generic grafana-admin --from-env-file=/dev/stdin
fi
