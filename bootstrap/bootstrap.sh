#!/usr/bin/env bash
# One-time setup of an empty cluster: install Argo CD, then hand control to Git.
# Safe to re-run until Argo CD has taken over; after that, change things in Git.
set -euo pipefail
cd "$(dirname "$0")/.."
# Only ever act on the minikube context, whatever else the kubeconfig holds.
context="${KUBE_CONTEXT:-minikube}"
kubectl() { command kubectl --context "$context" "$@"; }

# Same chart version as the self-managing Application, so there is no drift.
version=$(awk '/chart: argo-cd/{f=1} f && /targetRevision:/{print $2; exit}' argocd/apps/argocd.yaml)

helm upgrade --install argocd argo-cd --kube-context "$context" \
  --repo https://argoproj.github.io/argo-helm --version "$version" \
  --namespace argocd --create-namespace \
  --values platform/argocd/values.yaml \
  --wait --timeout 10m

if [[ "${1:-}" == "--root" ]]; then
  kubectl apply -f argocd/root.yaml
else
  echo "Argo CD installed. Once main holds argocd/apps, run: $0 --root"
fi
