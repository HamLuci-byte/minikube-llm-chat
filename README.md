# minikube-llm-chat
Self-hosted LLM chat on Kubernetes: Ollama, a streaming FastAPI gateway, ingress load balancing, monitoring and load tests.

Everything runs on CPU on a single minikube node and is deployed with Argo CD and Helm.

## Layout
| Path | Holds |
|---|---|
| `bootstrap/` | One-time Argo CD install |
| `argocd/` | Root application and child applications |
| `platform/` | Helm values for upstream charts |
| `app/` | FastAPI gateway and chat page |
| `tests/` | Gateway tests against a fake Ollama |
| `charts/llm/` | Our chart: gateway, Ollama, model download, namespace limits |
| `scripts/` | Acceptance checks |

## Bootstrap
Start an empty cluster with Calico:

    minikube start --driver=docker --cpus=6 --memory=7168 --cni=calico

Then, with `kubectl` pointed at it:

    ./bootstrap/bootstrap.sh --root

Argo CD UI:

    kubectl -n argocd port-forward svc/argocd-server 8081:443
    kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d

## Run the gateway locally
Set up once and run the tests:

    python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
    .venv/bin/pytest

To chat with the model in the cluster, forward Ollama in one terminal:

    kubectl -n llm port-forward svc/ollama 11434:11434

Start the gateway in another, then open http://127.0.0.1:8000:

    OLLAMA_URL=http://127.0.0.1:11434 .venv/bin/uvicorn main:app --app-dir app --port 8000

Settings are environment variables; see `app/config.py`.

## Open the chat
With the SSH tunnel up and `127.0.0.1 llm.lab.local` in `/etc/hosts`, go to http://llm.lab.local:8080.

Traefik spreads requests over the gateway pods, which scale from 2 to 3 on CPU. All of them share one Ollama pod, so extra gateway pods add queue space, not speed.

## Deploy a new gateway version
1. Commit the change under `app/` and push. CI tests it and publishes `ghcr.io/hamluci-byte/minikube-llm-chat:sha-<commit>`.
2. Set `gateway.tag` in `charts/llm/values.yaml` to that tag.
3. Merge. Argo CD rolls out the new pods.

To open the deployed chat at http://127.0.0.1:8000:

    kubectl -n llm port-forward svc/chat-gateway 8000:80
