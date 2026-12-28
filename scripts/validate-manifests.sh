#!/usr/bin/env bash
# Renders everything Argo CD would apply and checks it against the Kubernetes
# schemas. Runs the same way on a laptop and in CI. Needs helm, kubectl and kubeconform.
set -euo pipefail
cd "$(dirname "$0")/.."

kubernetes=1.37.0
# Schemas for the Argo CD Application type, pinned to a commit.
crds='https://raw.githubusercontent.com/datreeio/CRDs-catalog/b2fda0af6c83ddb67f0f3190d0170c5daac622e6/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
out="${OUT:-$(mktemp -d)}"

helm lint --strict charts/llm
helm template llm charts/llm --namespace llm --kube-version "$kubernetes" >"$out/llm.yaml"
kubectl kustomize monitoring >"$out/dashboards.yaml"

# Upstream charts, at the versions the Argo CD apps pin, with our values.
for app in argocd/apps/*.yaml; do
  name=$(basename "$app" .yaml)
  chart=$(awk '$1=="chart:"{print $2}' "$app")
  [ -n "$chart" ] || continue
  repo=$(awk '$2=="repoURL:"{url=$3} $1=="chart:"{print url; exit}' "$app")
  version=$(awk '$1=="chart:"{f=1} f && $1=="targetRevision:"{print $2; exit}' "$app")
  echo "rendering $name ($chart $version)"
  helm template "$name" "$chart" --repo "$repo" --version "$version" --namespace "$name" \
    --kube-version "$kubernetes" --values "platform/$name/values.yaml" >"$out/$name.yaml"
done

# CustomResourceDefinitions have no schema of their own to check against.
kubeconform -strict -summary -kubernetes-version "$kubernetes" -skip CustomResourceDefinition \
  -schema-location default -schema-location "$crds" \
  "$out"/*.yaml argocd/root.yaml argocd/apps/*.yaml
