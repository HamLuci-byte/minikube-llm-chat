# minikube-llm-chat
Self-hosted LLM chat on Kubernetes: Ollama, a streaming FastAPI gateway, ingress load balancing, monitoring and load tests.

Everything runs on CPU on a single minikube node and is deployed with Argo CD and Helm.

## Layout
| Path | Holds |
|---|---|
| `bootstrap/` | One-time Argo CD install |
| `argocd/` | Root application and child applications |
| `platform/` | Helm values for upstream charts |
| `charts/llm/` | Our chart: Ollama, model download, namespace limits |
| `scripts/` | Acceptance checks |

## Bootstrap
Start an empty cluster with Calico:

    minikube start --driver=docker --cpus=6 --memory=7168 --cni=calico

Then, with `kubectl` pointed at it:

    ./bootstrap/bootstrap.sh --root

Argo CD UI:

    kubectl -n argocd port-forward svc/argocd-server 8081:443
    kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
