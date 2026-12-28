# minikube-llm-chat

A self-hosted LLM chat service on Kubernetes, running on **CPU only**, deployed entirely with **Argo CD** and **Helm**.

It serves `llama3.2:1b` with Ollama behind a FastAPI gateway that streams answers, queues requests and sheds load, so that one small inference pod stays usable.

## Highlights
- **GitOps:** an app-of-apps where Argo CD manages everything, itself included. A change is a pull request.
- **Streaming:** tokens reach the browser as server-sent events, through the ingress without buffering.
- **Backpressure:** each gateway pod runs 2 requests and queues 8, then answers `429` with `Retry-After`. A disconnect frees its slot at once.
- **Availability:** zero-downtime rollouts, autoscaling and a disruption budget for the gateway.
- **Hardened pods:** non-root, read-only filesystem, no capabilities, under the `restricted` Pod Security level.
- **CI:** GitHub Actions tests the code, scans and publishes the image to GHCR, and validates every manifest Argo CD would apply.

## Architecture
```mermaid
flowchart LR
    user([Browser]) --> traefik[Traefik ingress]
    subgraph llm [namespace: llm]
        gw[chat-gateway<br/>FastAPI, 2 to 3 pods] --> ollama[Ollama<br/>1 pod, CPU]
        ollama --- pvc[(model volume)]
        job[model-pull Job] --> pvc
    end
    traefik --> gw
    git[(Git repository)] -. sync .-> argo[Argo CD] -. deploys .-> llm
    ci[GitHub Actions] -. image .-> ghcr[(GHCR)] -.-> gw
```

## Stack
| Area | Tools |
|---|---|
| Cluster | minikube (Docker driver), Calico |
| Delivery | Argo CD, Helm, GitHub Actions, GHCR |
| Traffic | Traefik, HorizontalPodAutoscaler, PodDisruptionBudget |
| Application | Python, FastAPI, httpx, plain HTML and JavaScript |
| Inference | Ollama, `llama3.2:1b` |

## Results so far
Measured on a mini PC (Ryzen 5 5560U) with 6 vCPUs given to the cluster. These are single runs, not a load test.

| Measure | Result |
|---|---|
| Generation speed | about 23 tokens per second |
| Time to first token through the ingress, model loaded | 0.17 s |
| Chat requests while a gateway pod was deleted | 20 of 20 succeeded |

## Design decisions
- **One inference pod.** Each model copy needs its own memory, so capacity comes from queueing, not replicas. Extra gateway pods add queue space, not speed.
- **Traefik, not ingress-nginx.** ingress-nginx was retired in March 2026.
- **Model on a volume, pulled by a Job.** Pods restart without downloading again.
- **Narrow ingress.** Only `/` and `/api` are routed; metrics and health checks stay inside the cluster.

## Quick start
You need `kubectl`, `helm` and `minikube`, and about 8 GB of RAM. Argo CD deploys from the repository URL in `argocd/`, so change that if you fork.

```bash
minikube start --driver=docker --cpus=6 --memory=7168 --cni=calico
./bootstrap/bootstrap.sh --root
./bootstrap/secrets.sh               # passwords are generated, not stored in Git
kubectl -n argocd get applications      # wait for Synced and Healthy
```

The first start downloads the Ollama image and the model, which takes several minutes. Then open the chat:

```bash
kubectl -n llm port-forward svc/chat-gateway 8000:80   # http://127.0.0.1:8000
```

Traefik serves all three web interfaces on port 80 of the node, chosen by host name:

| Host name | Service | Login |
|---|---|---|
| `argocd.localhost` | Argo CD | `admin` |
| `grafana.localhost` | Grafana | `admin` |
| any other | Chat | none |

Point the names at wherever port 80 is reachable, either in your hosts file or through a forwarded port, for example `http://grafana.localhost:8080` over SSH.

Passwords:

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

## Monitoring
Prometheus scrapes the gateway pods and the container metrics. The Grafana dashboard in `monitoring/` shows request rate, time to first token, tokens per second, queue length, and pod memory and CPU.

## Security
- **Network:** the `llm` namespace denies all traffic except ingress to the gateway, gateway to Ollama, metrics scraping, DNS and the model download. Ollama cannot reach the internet.
- **Pods:** `restricted` Pod Security on `llm`, `baseline` on `argocd` and `monitoring`. Traefik needs a host port, so its namespace is not restricted.
- **Images:** CI fails on critical vulnerabilities that have a fix, and every action is pinned to a commit.
- **Secrets:** none in Git. An API key for the chat is optional: `./bootstrap/secrets.sh --api-key`.

## Checks
```bash
./scripts/check-phase1.sh                              # the model answers inside the cluster
./scripts/check-phase6.sh                              # other namespaces cannot reach the model
URL="http://$(minikube ip)" ./scripts/check-phase4.sh   # chat survives losing a pod
```

## CI
| Workflow | Runs on | Does |
|---|---|---|
| `ci` | changes to the app or tests | lint, tests, image build and vulnerability scan; publishes on push |
| `manifests` | pull requests and `main` | renders all charts, validates them against the Kubernetes schemas and scans our chart |

Run the manifest check locally with `./scripts/validate-manifests.sh` (needs `kubeconform`).

## Development
```bash
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/pytest && .venv/bin/ruff check app tests
```

To run the gateway against the model in the cluster:

```bash
kubectl -n llm port-forward svc/ollama 11434:11434
OLLAMA_URL=http://127.0.0.1:11434 .venv/bin/uvicorn main:app --app-dir app --port 8000
```

Settings are environment variables; see `app/config.py`.

To release a gateway change: push it, wait for CI to publish `sha-<commit>`, set `gateway.tag` in `charts/llm/values.yaml` to that tag, and merge.

## Layout
| Path | Holds |
|---|---|
| `bootstrap/` | One-time Argo CD install and secrets |
| `argocd/` | Root application and child applications |
| `platform/` | Helm values for upstream charts |
| `monitoring/` | Grafana dashboard |
| `charts/llm/` | Our chart: gateway, Ollama, model download, ingress, limits |
| `app/` | FastAPI gateway and chat page |
| `tests/` | Gateway tests against a fake Ollama |
| `scripts/` | Acceptance checks |

## Roadmap
- [x] Argo CD bootstrap
- [x] Model serving
- [x] Gateway and chat page
- [x] Container image and deployment
- [x] Ingress, load balancing and autoscaling
- [x] Prometheus and Grafana dashboards
- [x] Network policies, API key, image scanning
- [x] CI: tests, image scan and manifest validation
- [ ] Load test and results
