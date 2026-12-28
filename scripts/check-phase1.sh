#!/usr/bin/env bash
# Phase 1 check: from a throwaway pod, list the models and send a test prompt.
set -euo pipefail
# Only ever act on the minikube context, whatever else the kubeconfig holds.
context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }
model="${MODEL:-llama3.2:1b}"

# The namespace enforces the restricted Pod Security level.
overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"check","image":"curlimages/curl:8.24.0","args":["sleep","600"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'

trap 'kubectl -n llm delete pod check --ignore-not-found --wait=false >/dev/null' EXIT
kubectl -n llm run check --image=curlimages/curl:8.24.0 --restart=Never --overrides="$overrides" >/dev/null
kubectl -n llm wait --for=condition=Ready pod/check --timeout=120s >/dev/null

tags=$(kubectl -n llm exec check -- curl -sf http://ollama.llm:11434/api/tags)
echo "$tags"
grep -q "\"$model\"" <<<"$tags" || { echo "FAIL: $model is not listed"; exit 1; }

kubectl -n llm exec check -- curl -sf --max-time 300 http://ollama.llm:11434/api/generate \
  -d "{\"model\":\"$model\",\"prompt\":\"In one sentence, what is Kubernetes?\",\"stream\":false}"
echo
echo "PASS"
