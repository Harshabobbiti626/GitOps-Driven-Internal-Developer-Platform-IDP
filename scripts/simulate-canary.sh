#!/usr/bin/env bash
set -euo pipefail

CTX="${1:-kind-idp-staging}"
NS="payments"
RELEASE="payments-edge"
GW_SVC="cilium-gateway-platform-gateway.gateway-system.svc.cluster.local"

echo "==> [1/5] Building payments-edge Docker image and loading into KinD (${CTX})..."
docker build -t ghcr.io/platform-idp/payments-edge:1.0.0 services/payments-edge
kind load docker-image ghcr.io/platform-idp/payments-edge:1.0.0 --name "${CTX#kind-}"

echo "==> [2/5] Deploying healthy baseline v1.0.0 via Golden Service Helm Chart..."
kubectl --context "$CTX" create namespace "$NS" --dry-run=client -o yaml | kubectl --context "$CTX" apply -f -
kubectl --context "$CTX" label namespace "$NS" shared-gateway-access=true --overwrite

helm --kube-context "$CTX" upgrade --install "$RELEASE" charts/golden-service \
  --namespace "$NS" \
  --values gitops/environments/services/payments-edge/staging.yaml \
  --set image.tag="1.0.0" \
  --wait

echo "==> [3/5] Triggering faulty Canary v1.1.0 (FAULT_INJECT_RATE=0.35 -> 35% HTTP 503)..."
kubectl --context "$CTX" -n "$NS" patch rollout "$RELEASE" --type='merge' -p '{
  "spec": {
    "template": {
      "spec": {
        "containers": [{
          "name": "golden-service",
          "env": [
            {"name": "FAULT_INJECT_RATE", "value": "0.35"},
            {"name": "SERVICE_VERSION", "value": "1.1.0-faulty"}
          ]
        }]
      }
    }
  }
}'

echo "==> [4/5] Driving synthetic North-South load through Cilium Gateway API (X-Canary: true)..."
kubectl --context "$CTX" -n default run loadgen --image=curlimages/curl:8.10.1 --restart=Never --rm -i -- \
  sh -c "for i in \$(seq 1 120); do curl -s -o /dev/null -H 'Host: payments.staging.idp.local' -H 'X-Canary: true' http://${GW_SVC}/api/v1/payments/quote; sleep 0.25; done" &
LOAD_PID=$!

echo "==> [5/5] Watching Argo Rollouts AnalysisRun abort & auto-rollback..."
for _ in $(seq 1 24); do
  PHASE=$(kubectl --context "$CTX" -n "$NS" get rollout "$RELEASE" -o jsonpath='{.status.phase}')
  MSG=$(kubectl --context "$CTX" -n "$NS" get rollout "$RELEASE" -o jsonpath='{.status.message}')
  echo "Rollout phase: ${PHASE} | ${MSG}"
  if [[ "$PHASE" == "Degraded" ]]; then
    echo "SUCCESS: Argo Rollouts automatically aborted faulty canary and restored 100% traffic to stable!"
    break
  fi
  sleep 5
done

wait "$LOAD_PID" || true
