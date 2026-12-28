#!/usr/bin/env bash
# Runs the load test, then asks Prometheus what the cluster saw. Needs k6.
set -euo pipefail
cd "$(dirname "$0")/.."

# Only ever act on the minikube context, whatever else the kubeconfig holds.
context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }

query() { # label promql
  printf '\n== %s\n' "$1"
  kubectl -n monitoring exec deploy/prometheus -c prometheus-server -- \
    wget -qO- "http://localhost:9090/api/v1/query?query=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$2")" |
    python3 -c 'import sys,json
for r in json.load(sys.stdin)["data"]["result"]:
    print("  ", r["metric"].get("pod", ""), round(float(r["value"][1]), 2))'
}

start=$(date +%s)
k6 run scripts/loadtest.js
sleep 30 # let Prometheus collect the last samples
end=$(date +%s)
window="$((end - start))s"

query "time to first token p50 (s, includes queue wait)" \
  "histogram_quantile(0.5, sum by (le) (increase(chat_time_to_first_token_seconds_bucket[$window])))"
query "time to first token p95 (s)" \
  "histogram_quantile(0.95, sum by (le) (increase(chat_time_to_first_token_seconds_bucket[$window])))"
query "peak tokens per second (1 minute rate)" \
  "max_over_time(sum(rate(chat_tokens_total[1m]))[$window:15s])"
query "peak memory per pod (MiB)" \
  "max by (pod) (max_over_time(container_memory_working_set_bytes{namespace=\"llm\",container!=\"\"}[$window])) / 1048576"
query "peak CPU per pod (cores)" \
  "max by (pod) (max_over_time(rate(container_cpu_usage_seconds_total{namespace=\"llm\",container!=\"\"}[1m])[$window:15s]))"
query "peak gateway pods" \
  "max_over_time(count(up{namespace=\"llm\"})[$window:15s])"

printf '\n== pods after the test\n'
kubectl -n llm get pods
printf '\nDashboard for this run:\nhttp://grafana.localhost:8080/d/llm-chat/llm-chat?from=%s000&to=%s000\n' "$start" "$end"
