# Runbook: Networking, Crossplane & Canary Troubleshooting

Use this operational playbook when diagnosing issues across the GitOps control plane, Cilium eBPF dataplane, Gateway API routing, or Argo Rollouts canary evaluations.

---

## 1. Diagnosing L3/L4/L7 Drops with Cilium Hubble

When a microservice reports timeouts, `Connection Refused`, or DNS resolution failures after a release:

```bash
# Stream real-time dropped packets and L7 HTTP verdicts for the target namespace
hubble observe --namespace payments --verdict DROPPED --follow

# Inspect DNS queries and NXDOMAIN failures from the canary pod
hubble observe --namespace payments --protocol dns --follow

# Check active CiliumNetworkPolicy enforcement status on pods
kubectl -n payments get ciliumnetworkpolicies.cilium.io -o wide
cilium connectivity status
```

**Root Cause & Fix**:
- If Hubble reports `Policy denied` for an egress IP/port or FQDN, add the upstream/downstream service or FQDN to `networking.allowedIngressServices` or `networking.allowedEgressFQDNs` in the service's GitOps `values.yaml` and open a PR.

---

## 2. Debugging Gateway API `HTTPRoute` & Canary Weight Splits

When external traffic returns `404` / `503` or canary weights do not shift:

```bash
# 1. Verify shared Gateway health in gateway-system
kubectl -n gateway-system get gateway,gatewayclass

# 2. Check HTTPRoute attachment status and backendRef weights
kubectl -n payments get httproute payments-edge -o yaml

# 3. Inspect Envoy/Cilium Gateway listener routes
kubectl -n gateway-system logs -l gateway.networking.k8s.io/gateway-name=platform-gateway --tail=100
```

**Common Causes**:
- Missing namespace label `shared-gateway-access: "true"` on the workload namespace.
- Hostname mismatch between `Gateway.spec.listeners[].hostname` and `HTTPRoute.spec.hostnames[]`.

---

## 3. Debugging Argo Rollouts & Prometheus `AnalysisRun` Aborts

When a Rollout pauses, aborts, or enters `Degraded`:

```bash
# Watch live Rollout progression and step weights
kubectl argo rollouts get rollout payments-edge -n payments --watch

# List recent AnalysisRuns and inspect failed metric measurements
kubectl -n payments get analysisrun
kubectl -n payments describe analysisrun <analysisrun-name>

# Manually promote or abort in emergency break-glass scenarios
kubectl argo rollouts abort payments-edge -n payments
kubectl argo rollouts undo payments-edge -n payments
```

**Verify Prometheus Scrape**:
```bash
# Ensure ServiceMonitor targets are UP
kubectl -n monitoring port-forward svc/prometheus-operated 9090:9090
# Query in browser/curl: up{job=~".*payments-edge.*"}
```

---

## 4. Debugging Crossplane + Terraform Claims

When a `NetworkFabric` or `ServiceDatabase` Claim stays `Ready: False`:

```bash
# 1. Check Claim status
kubectl -n payments get networkfabric,servicedatabase

# 2. Trace Composite Resource (XR) and Terraform Workspace
kubectl get xnetworkfabric,xservicedatabase
kubectl get workspace.tf.upbound.io -o wide
kubectl describe workspace.tf.upbound.io <workspace-name>

# 3. Inspect provider-terraform pod logs for HCL / AWS IAM errors
kubectl -n crossplane-system logs -l pkg.crossplane.io/provider=provider-terraform --tail=200
```

---

## 5. Resolving Kyverno Admission Rejections in ArgoCD

If ArgoCD reports `SyncFailed` with a Kyverno policy error:
- **`disallow-raw-loadbalancer`**: Change `Service.spec.type` to `ClusterIP` and route via `HTTPRoute`.
- **`disallow-host-network`**: Remove `hostNetwork: true` or `hostPort` from pod specs.
- **`require-crossplane-deletion-policy`**: Set `spec.parameters.deletionProtection: true` on production `ServiceDatabase` Claims.

