#!/usr/bin/env bash
set -euo pipefail

GATEWAY_API_VERSION="v1.1.0"
CILIUM_VERSION="1.16.1"
ARGOCD_VERSION="7.4.5"
CROSSPLANE_VERSION="1.17.1"

echo "==> [1/6] Creating Management, Staging, and Production KinD clusters..."
kind create cluster --config scripts/kind-config-mgmt.yaml --wait 120s
kind create cluster --config scripts/kind-config-staging.yaml --wait 120s
kind create cluster --config scripts/kind-config-production.yaml --wait 120s

echo "==> [2/6] Installing Kubernetes Gateway API CRDs (v${GATEWAY_API_VERSION})..."
for ctx in kind-idp-staging kind-idp-production; do
  kubectl --context "$ctx" apply -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml"
done

echo "==> [3/6] Installing Cilium eBPF CNI + Hubble + Gateway Controller on Workload Clusters..."
helm repo add cilium https://helm.cilium.io/ >/dev/null
helm repo add argo https://argoproj.github.io/argo-helm >/dev/null
helm repo add crossplane-stable https://charts.crossplane.io/stable >/dev/null
helm repo update >/dev/null

for ctx in kind-idp-staging kind-idp-production; do
  API_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${ctx#kind-}-control-plane")
  helm --kube-context "$ctx" upgrade --install cilium cilium/cilium \
    --version "${CILIUM_VERSION}" \
    --namespace kube-system \
    --values gitops/platform-addons/cilium/values.yaml \
    --set k8sServiceHost="${API_IP}" \
    --set k8sServicePort=6443 \
    --wait
  kubectl --context "$ctx" apply -f gitops/platform-addons/cilium/kind-lb-ipam.yaml
done

echo "==> [4/6] Installing ArgoCD & Crossplane on Management Cluster (kind-idp-mgmt)..."
helm --kube-context kind-idp-mgmt upgrade --install argocd argo/argo-cd \
  --version "${ARGOCD_VERSION}" \
  --namespace argocd --create-namespace --wait

helm --kube-context kind-idp-mgmt upgrade --install crossplane crossplane-stable/crossplane \
  --version "${CROSSPLANE_VERSION}" \
  --namespace crossplane-system --create-namespace --wait

echo "==> [5/6] Provisioning Dev TLS Secret & Shared Gateway API Listeners..."
TMP_DIR=$(mktemp -d)
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout "${TMP_DIR}/tls.key" -out "${TMP_DIR}/tls.crt" \
  -subj "/CN=*.idp.local/O=IDP-NetOps" >/dev/null 2>&1

for ctx in kind-idp-staging kind-idp-production; do
  kubectl --context "$ctx" create namespace gateway-system --dry-run=client -o yaml | kubectl --context "$ctx" apply -f -
  kubectl --context "$ctx" -n gateway-system create secret tls platform-wildcard-tls \
    --cert="${TMP_DIR}/tls.crt" --key="${TMP_DIR}/tls.key" --dry-run=client -o yaml | kubectl --context "$ctx" apply -f -
  kubectl --context "$ctx" apply -f gitops/platform-addons/gateway-api/gateways.yaml
done
rm -rf "${TMP_DIR}"

echo "==> [6/6] Sandbox ready! Next steps:"
echo "  1. argocd cluster add kind-idp-staging --label idp.platform.io/role=workload --label env=staging"
echo "  2. argocd cluster add kind-idp-production --label idp.platform.io/role=workload --label env=production"
echo "  3. kubectl --context kind-idp-mgmt apply -f gitops/bootstrap/root-app.yaml"
