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
<p align="center">
  <img src="Screenshot/01-architecture.svg" alt="System overview: a browser reaches Traefik, which routes to the chat gateway, Argo CD and Grafana inside a single-node minikube cluster; the gateway calls one Ollama pod" width="560">
</p>

Everything sits in one cluster, split by namespace.

- **Request path:** the browser reaches Traefik, which picks an app by host name. Chat requests go to a gateway pod, which queues them and streams the answer back from the single Ollama pod.
- **Delivery path:** Argo CD pulls the desired state from this repository. GitHub Actions builds the gateway image and publishes it to GHCR.
- **Metrics path:** Prometheus scrapes the gateway and the containers, and Grafana draws the results.

## Stack
| Area | Tools |
|---|---|
| Cluster | minikube (Docker driver), Calico |
| Delivery | Argo CD, Helm, GitHub Actions, GHCR |
| Traffic | Traefik, HorizontalPodAutoscaler, PodDisruptionBudget |
| Application | Python, FastAPI, httpx, plain HTML and JavaScript |
| Inference | Ollama, `llama3.2:1b` |

## Load test results
Measured with k6 on a mini PC (Ryzen 5 5560U), with 6 vCPUs given to the cluster and the client connected over SSH. One run of each scenario.

| Measure | Ramp, 1 to 10 users (6 min) | Burst, 40 users (1 min) |
|---|---|---|
| Requests answered | 107 | 28 |
| Turned away with `429` | 0% | 81% (123 of 151) |
| Failed | 0 | 0 |
| Time per answer, median | 18 s | 47 s |
| Time per answer, p95 | 34 s | 63 s |

Across the whole run:

| Measure | Result |
|---|---|
| Peak throughput | 24.5 tokens per second |
| Time to first token, p50 / p95, including queue wait | 18 s / 54 s |
| Peak Ollama memory (limit 2560 MiB) | 1925 MiB |
| Peak Ollama CPU | 5.6 of 6 cores |
| Peak memory per gateway pod | 43 MiB |

With the model idle, a single request gets its first token in about 0.2 s.

### The run on the dashboard
<p align="center">
  <a href="Screenshot/Result.png"><img src="Screenshot/Result.png" alt="Grafana dashboard during the load test, with six panels: request rate, time to first token, tokens per second, queue, pod memory and pod CPU" width="900"></a>
</p>

The ramp starts around 21:51 and the burst ends it, just before 22:00.

| Panel | What to look for |
|---|---|
| Chat requests per second | The yellow spike is the burst being turned away with `429` |
| Time to first token | Climbs steadily as requests wait longer in the queue |
| Tokens generated per second | Levels off in the low twenties however many users there are |
| Queue | Running stops at 4 (2 per pod); waiting reaches 16 in the burst, so all 20 places are taken |
| Pod memory | Ollama stays flat under 2 GiB; the gateways are barely visible |
| Pod CPU | Ollama takes nearly all 6 cores; the gateways stay near zero |

### What the numbers show
- **Inference is the bottleneck.** Ollama used nearly every core while the gateways sat at about 0.02 cores. More users mean longer waits, not more tokens per second.
- **Load shedding works.** At four times the ramp's peak, the extra requests were refused at once and every accepted request was answered.
- **CPU autoscaling never triggered.** The gateway mostly waits on Ollama, so its CPU stays low however long the queue is. Scaling on queue depth would follow the load, though more gateway pods would still add only queue space.

Run it yourself with `./scripts/loadtest.sh` (needs `k6`).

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
Prometheus scrapes the gateway pods and the container metrics. The Grafana dashboard in `monitoring/` shows request rate, time to first token, tokens per second, queue length, and pod memory and CPU. See it [under load](#the-run-on-the-dashboard).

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
| `scripts/` | Acceptance checks and load test |
| `Screenshot/` | Diagram and dashboard images used here |

## Roadmap
- [x] Argo CD bootstrap
- [x] Model serving
- [x] Gateway and chat page
- [x] Container image and deployment
- [x] Ingress, load balancing and autoscaling
- [x] Prometheus and Grafana dashboards
- [x] Network policies, API key, image scanning
- [x] CI: tests, image scan and manifest validation
- [x] Load test and results
