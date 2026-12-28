#!/usr/bin/env bash
# Creates the secrets that must not live in Git. Existing ones are left alone.
# With --api-key, the chat also asks for a key.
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

if [[ "${1:-}" == "--api-key" ]]; then
  if kubectl -n llm get secret chat-api-key >/dev/null 2>&1; then
    echo "chat-api-key already exists"
  else
    printf 'API_KEY=%s\n' "$(openssl rand -hex 24)" |
      kubectl -n llm create secret generic chat-api-key --from-env-file=/dev/stdin
    echo "Restart the gateway to use it: kubectl --context $context -n llm rollout restart deploy/chat-gateway"
  fi
fi
