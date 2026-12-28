#!/usr/bin/env bash
# Phase 1 check: list the models and send a test prompt. Runs in a gateway pod,
# because the network policies let nothing else reach Ollama.
set -euo pipefail

# Only ever act on the minikube context, whatever else the kubeconfig holds.
context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }

kubectl -n llm exec -i deploy/chat-gateway -- python - <<'PY'
import json, os, sys, urllib.request

url, model = os.environ["OLLAMA_URL"], os.environ["MODEL"]
with urllib.request.urlopen(f"{url}/api/tags", timeout=30) as r:
    names = [m["name"] for m in json.load(r)["models"]]
print("models:", names)
if model not in names:
    sys.exit(f"FAIL: {model} is not listed")
body = {"model": model, "prompt": "In one sentence, what is Kubernetes?", "stream": False}
request = urllib.request.Request(f"{url}/api/generate", data=json.dumps(body).encode())
with urllib.request.urlopen(request, timeout=300) as r:
    print(json.load(r)["response"])
print("PASS")
PY
