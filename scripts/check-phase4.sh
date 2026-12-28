#!/usr/bin/env bash
# Phase 4 check: chat through the ingress while one gateway pod is deleted.
set -euo pipefail
# Only ever act on the minikube context, whatever else the kubeconfig holds.
context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }
url="${URL:-http://localhost:8080}"
requests="${REQUESTS:-20}"
body='{"messages":[{"role":"user","content":"Say hello."}]}'

code=$(curl -s -o /dev/null -w '%{http_code}' "$url/metrics")
[ "$code" = 404 ] || { echo "FAIL: /metrics is reachable from outside ($code)"; exit 1; }

since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
failed=0
victim=$(kubectl -n llm get pods -l app=chat-gateway -o name | head -1)
for i in $(seq 1 "$requests"); do
  if [ "$i" = 5 ]; then
    echo "deleting $victim"
    kubectl -n llm delete "$victim" --wait=false >/dev/null
  fi
  reply=$(curl -s --max-time 60 -H 'Content-Type: application/json' -H "X-API-Key: ${API_KEY:-}" -d "$body" "$url/api/chat" || true)
  grep -q '^event: done' <<<"$reply" || { failed=$((failed + 1)); echo "request $i failed: ${reply:0:200}"; }
  sleep 1
done

kubectl -n llm rollout status deploy/chat-gateway --timeout=120s >/dev/null
echo "chat requests served per running pod:"
for pod in $(kubectl -n llm get pods -l app=chat-gateway -o name); do
  echo "  $pod: $(kubectl -n llm logs "$pod" --since-time="$since" | grep -c 'POST /api/chat' || true)"
done

[ "$failed" = 0 ] || { echo "FAIL: $failed of $requests requests failed"; exit 1; }
echo "PASS: $requests of $requests requests succeeded"
