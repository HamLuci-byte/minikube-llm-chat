#!/usr/bin/env bash
# Phase 6 check: the network policies block what they should and nothing more.
set -euo pipefail

# Only ever act on the minikube context, whatever else the kubeconfig holds.
context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }

overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"netcheck","image":"curlimages/curl:8.24.0","args":["sleep","600"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'
trap 'kubectl -n default delete pod netcheck --ignore-not-found --wait=false >/dev/null' EXIT
kubectl -n default run netcheck --image=curlimages/curl:8.24.0 --restart=Never --overrides="$overrides" >/dev/null
kubectl -n default wait --for=condition=Ready pod/netcheck --timeout=120s >/dev/null

failed=0
report() { # expected actual description
  if [ "$1" = "$2" ]; then echo "ok    $3: $2"; else echo "FAIL  $3: $2, expected $1"; failed=1; fi
}
outsider() {
  if kubectl -n default exec netcheck -- curl -s -o /dev/null --max-time 8 "$1"; then echo open; else echo blocked; fi
}
gateway() { # host port
  if kubectl -n llm exec deploy/chat-gateway -- python -c \
    "import socket; socket.create_connection(('$1', $2), 8)" >/dev/null 2>&1; then echo open; else echo blocked; fi
}

# The first line proves the test pod has a working network.
report open    "$(outsider http://traefik.traefik:80)"           "other namespace to Traefik"
report blocked "$(outsider http://ollama.llm:11434/api/tags)"    "other namespace to Ollama"
report blocked "$(outsider http://chat-gateway.llm:80/healthz)"  "other namespace to the gateway"
report open    "$(gateway ollama 11434)"                         "gateway to Ollama"
report blocked "$(gateway registry.ollama.ai 443)"               "gateway to the internet"

up=$(kubectl -n monitoring exec deploy/prometheus -c prometheus-server -- \
  wget -qO- 'http://localhost:9090/api/v1/query?query=sum(up{namespace="llm"})' |
  sed -n 's/.*,"\([0-9]*\)"\].*/\1/p')
if [ "${up:-0}" -ge 2 ]; then echo "ok    Prometheus scrapes $up gateway pods"; else echo "FAIL  Prometheus scrapes ${up:-0} gateway pods"; failed=1; fi

if [ "$failed" = 0 ]; then echo "PASS"; else exit 1; fi
