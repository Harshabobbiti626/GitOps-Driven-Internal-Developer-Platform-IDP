# GitOps-Driven Internal Developer Platform (IDP)

A production-grade **Internal Developer Platform (IDP)** built around a **programmable eBPF networking control plane**. It replaces ad-hoc Terraform scripts, manual NetOps tickets, and risky all-or-nothing deployments with a **1-click self-service Golden Path**—uniting **Spotify Backstage**, **Crossplane + Terraform**, **Cilium eBPF & Kubernetes Gateway API**, **Kyverno**, **ArgoCD**, **Argo Rollouts**, and **Prometheus + Hubble** observability.

---

## 1. What Exact Problem We Solved (Before vs. After)

In growing engineering organizations, shipping a single microservice triggers a slow, fragile **"TicketOps"** bottleneck:

| Pain Point (Before) | How This Platform Solves It (After) |
| :--- | :--- |
| **Network & Cloud TicketOps**: Developers wait days for VPC subnets, security groups, TLS, DNS, and databases. | **1-Click Self-Service (`Backstage` -> `Crossplane`)**: Developers pick an `exposureTier` (`edge-public` or `internal-mesh`) and DB size in Backstage; a PR is generated automatically with validated infrastructure Claims. |
| **Terraform Drift & Script Sprawl**: Copy-pasted HCL and laptop `terraform apply` runs cause undocumented drift and inconsistent blast-radius isolation. | **Continuous Drift Reconciliation (`Crossplane + Terraform`)**: Audited Terraform HCL modules (`vpc-fabric`, `private-rds`) run behind Kubernetes CRDs (`NetworkFabric`, `ServiceDatabase`) that continuously reconcile cloud state. |
| **Flat Networks & Raw LoadBalancers**: Every pod can reach every other pod, and developers expose unapproved `LoadBalancer` Services with vendor-specific Ingress annotations. | **Zero-Trust eBPF + Gateway API (`Cilium` + `Kyverno`)**: `kube-proxy` is replaced with eBPF, North-South traffic is separated between NetOps (`Gateway`) and App teams (`HTTPRoute`), and Kyverno blocks raw `LoadBalancer` / `hostNetwork` pods at admission time. |
| **Blind All-or-Nothing Deployments**: `helm upgrade` shifts 100% of traffic immediately, failing only after users hit errors or silent network/DNS policy drops. | **SLO-Gated Canary Delivery (`Argo Rollouts` + `Prometheus` + `Hubble`)**: Traffic shifts incrementally (`10% -> 35% -> 70%`) and rolls back automatically within seconds if HTTP 5xx, p99 latency, or Cilium eBPF packet drops breach SLOs. |

---

## 2. System Architecture & End-to-End Flow

### Platform Control Plane & Cluster Topology

```mermaid
flowchart LR
    Dev["Product Engineer"] -->|"1. 1-Click Template"| BS["Spotify Backstage Portal"]
    BS -->|"2. Opens GitOps PR"| Git["Git Repository (Single Source of Truth)"]

    subgraph Mgmt["Management Cluster (idp-mgmt)"]
        Argo["ArgoCD + ApplicationSets"]
        XP["Crossplane + Provider-Terraform"]
        KyvM["Kyverno (Claim Guardrails)"]
        Git -->|"3. Reconciles"| Argo
        Argo -->|"4a. Syncs Claims"| KyvM --> XP
    end

    XP -->|"5. Reconciles VPC / Subnets / RDS"| AWS["AWS Cloud & Network Fabric"]

    subgraph Workload["Staging & Production Workload Clusters"]
        KyvW["Kyverno (Network Guardrails)"]
        Cilium["Cilium eBPF CNI + WireGuard + Hubble"]
        GW["Cilium Gateway API (Gateway + HTTPRoute)"]
        Rollouts["Argo Rollouts Controller"]
        Prom["Prometheus (App + Hubble SLIs)"]
        Svc["Microservice Pods (Stable & Canary)"]

        Argo -->|"4b. Syncs Addons & Golden Helm Chart"| KyvW --> Rollouts
        Rollouts -->|"6. Shifts L7 Weights"| GW
        GW -->|"7. Routes L7 Traffic"| Svc
        Cilium -->|"8. Exports L4/L7 & Drop Metrics"| Prom
        Prom -->|"9. Evaluates SLOs (Promote / Abort)"| Rollouts
    end
```

### Automated Canary Rollback Sequence (Application + Network Telemetry)

```mermaid
sequenceDiagram
    participant Dev as Developer / CI
    participant Argo as ArgoCD
    participant Rollout as Argo Rollouts
    participant GW as Gateway API (HTTPRoute)
    participant Prom as Prometheus (App + Hubble)

    Dev->>Argo: Push new container tag / fault config
    Argo->>Rollout: Sync Canary ReplicaSet
    Rollout->>GW: Shift L7 HTTPRoute weight (e.g., 20% canary / 80% stable)
    loop Every 20s-30s AnalysisRun
        Rollout->>Prom: Query HTTP 5xx rate, p99 latency, and hubble_drop_total
        alt All App & Network SLIs Healthy
            Prom-->>Rollout: Pass -> Promote next weight step
        else 5xx > threshold OR p99 > threshold OR Hubble drops spike
            Prom-->>Rollout: Fail -> Trigger Immediate Abort
            Rollout->>GW: Restore 100% weight to Stable Service
            Rollout->>Rollout: Scale down Canary & mark Degraded
        end
    end
```

---

## 3. Networking Platform Engineering Deep-Dive

This repository is engineered specifically to demonstrate **production networking platform architecture** across all 5 layers:

| Layer | Implementation in This Repo | Why It Matters |
| :--- | :--- | :--- |
| **1. Cloud IPAM & VPC Underlay** | [`vpc-fabric`](infrastructure/terraform-modules/vpc-fabric/main.tf) + [`XNetworkFabric`](infrastructure/crossplane/apis/xnetworkfabric-xrd.yaml) | Enforces non-overlapping environment CIDRs (`10.20.0.0/16` Staging vs `10.30.0.0/16` Prod), zero-internet-route `isolated_db` subnets, locked default security groups, and VPC Flow Logs. |
| **2. eBPF Dataplane (`kube-proxy` Replacement)** | [`cilium/values.yaml`](gitops/platform-addons/cilium/values.yaml) + [`kind-config-staging.yaml`](scripts/kind-config-staging.yaml) | Disables `kindnet` and `kube-proxy` (`kubeProxyMode: "none"`) so Cilium runs in true eBPF `kubeProxyReplacement: true` mode with O(1) service routing and WireGuard pod-to-pod encryption. |
| **3. Role-Separated Gateway API** | [`gateways.yaml`](gitops/platform-addons/gateway-api/gateways.yaml) + [`httproute.yaml`](charts/golden-service/templates/httproute.yaml) | Platform NetOps owns the shared `Gateway` + TLS (`platform-wildcard-tls`) in `gateway-system`; app teams deploy `HTTPRoute` via Helm only when their namespace carries `shared-gateway-access: "true"`. Supports `X-Canary: true` header-based dark launches. |
| **4. L3/L4/L7 + DNS Zero-Trust** | [`cilium-network-policy.yaml`](charts/golden-service/templates/cilium-network-policy.yaml) + [`networking-policies.yaml`](gitops/platform-addons/kyverno-policies/workload/networking-policies.yaml) | Every service receives default-deny ingress/egress permitting only `gateway-system`, Prometheus `GET /metrics`, `kube-dns`, and declared HTTP method/path or FQDN allowlists. Kyverno blocks raw `LoadBalancer` Services and `hostNetwork` pods. |
| **5. Full-Stack Canary SLO Gates** | [`analysis-template.yaml`](charts/golden-service/templates/analysis-template.yaml) + [`servicemonitor.yaml`](charts/golden-service/templates/servicemonitor.yaml) | Evaluates HTTP success rate, p99 latency, and Cilium `hubble_drop_total` eBPF drops—catching both application exceptions and silent network/policy regressions. |

---

## 4. What Happens Step-by-Step (System Mechanics)

1. **Backstage Onboarding -> GitOps Auto-Discovery**:
   - [Backstage Template](backstage/templates/microservice-api/template.yaml) generates a Go repository and opens a PR writing `service.json`, `staging.yaml`, and `production.yaml` into `gitops/environments/services/<service>/`.
   - [workloads-appset.yaml](gitops/bootstrap/workloads-appset.yaml) uses an ArgoCD **Git File Generator** (`gitops/environments/services/*/service.json`) combined with a cluster selector (`idp.platform.io/role: workload`) to deploy the service automatically to Staging and Production.
2. **Ordered Platform Bootstrap via Sync Waves**:
   - [platform-addons-appset.yaml](gitops/bootstrap/platform-addons-appset.yaml) deploys Kyverno (`wave: -2`), Prometheus + Kyverno policies (`wave: -1`), Argo Rollouts with the Gateway API plugin (`wave: 0`), and Gateway listeners (`wave: 1`).
   - [crossplane-appset.yaml](gitops/bootstrap/crossplane-appset.yaml) reconciles Crossplane XRDs, `provider-terraform`, Compositions, and Claims with `prune: false` to prevent accidental deletion of cloud infrastructure.
3. **Dynamic Cloud Wiring Without Hardcoded IDs**:
   - `ServiceDatabase` Claims ([staging](infrastructure/crossplane/claims/staging/infra-claims.yaml), [production](infrastructure/crossplane/claims/production/infra-claims.yaml)) omit raw VPC/subnet IDs; [private-rds/main.tf](infrastructure/terraform-modules/private-rds/main.tf) dynamically discovers the matching `XNetworkFabric` VPC and `isolated-data` subnets via AWS tags, while Kyverno on `idp-mgmt` ([crossplane-policies.yaml](gitops/platform-addons/kyverno-policies/mgmt/crossplane-policies.yaml)) enforces `deletionProtection: true` for production databases.
4. **Telemetry & Fault-Injection Verification**:
   - [services/payments-edge](services/payments-edge/cmd/server/main.go) exposes `/healthz`, `/readyz`, `/api/v1/payments/quote`, and Prometheus `/metrics` with `FAULT_INJECT_RATE` and `FAULT_LATENCY_MS` toggles.
   - A dedicated `<service>-metrics` Service prevents Prometheus from double-scraping `-stable` and `-canary` Services while keeping pod `role=stable|canary` labels intact.

---

## 5. Quick Start & Verification

### A. Verify Cross-System Contracts Locally (Node.js only)

Runs immediately with zero cluster dependencies to validate JSON schemas, Backstage->ArgoCD path alignment, Kyverno cluster split, Prometheus/ServiceMonitor wiring, and Crossplane/Terraform contracts:

```bash
node scripts/verify-platform.mjs
```

### B. Full Local Multi-Cluster eBPF Sandbox (3 Commands)

> **Prerequisites**: Docker, `kind`, `kubectl`, `helm`, `openssl`, and `argocd` CLI.

```bash
# 1. Spin up Mgmt, Staging, and Production KinD clusters with Cilium eBPF + Gateway API + LB IPAM + Dev TLS
./scripts/kind-up.sh

# 2. Register workload clusters in ArgoCD and bootstrap the GitOps Root App
argocd cluster add kind-idp-staging --label idp.platform.io/role=workload --label env=staging
argocd cluster add kind-idp-production --label idp.platform.io/role=workload --label env=production
kubectl --context kind-idp-mgmt apply -f gitops/bootstrap/root-app.yaml

# 3. Trigger a faulty canary (35% HTTP 503) through Cilium Gateway API and watch Prometheus auto-rollback
./scripts/simulate-canary.sh
```

---

## 6. Repository Map

```text
.
├── backstage/
│   ├── app-config.yaml                         # Portal config (GitHub, ArgoCD, multi-cluster K8s)
│   ├── catalog/catalog-info.yaml               # Domain, System, Group & payments-edge Component
│   └── templates/microservice-api/             # 1-click Golden Path Scaffolder + Go app & GitOps skeleton
├── charts/golden-service/                      # Production Helm chart (Rollout, HTTPRoute, CiliumNetPol, AnalysisTemplate)
├── docs/
│   ├── architecture/                           # ADRs (Cilium/Gateway API, Crossplane+TF, Canary SLOs)
│   └── runbooks/                               # Operational playbook (Hubble drops, Gateway routes, Rollouts, Crossplane)
├── gitops/
│   ├── bootstrap/                              # Root App & ArgoCD ApplicationSets (Git File + Matrix generators)
│   ├── environments/services/payments-edge/    # Service descriptor + Staging & Production Helm value overrides
│   └── platform-addons/                        # Cilium eBPF, LB IPAM, Gateway API, Kyverno, Prometheus, Argo Rollouts
├── infrastructure/
│   ├── crossplane/                             # XRDs, Pipeline Compositions, ProviderConfigs, Staging/Prod Claims
│   └── terraform-modules/                      # Audited AWS vpc-fabric & private-rds HCL modules
├── scripts/                                    # KinD eBPF sandbox bootstrap, Canary fault simulation, Contract verifier
└── services/payments-edge/                     # Production Go 1.22 microservice + unit tests + distroless Dockerfile
```

---

## 7. Key Configuration & Troubleshooting Playbook

| Variable / Setting | Purpose | Example |
| :--- | :--- | :--- |
| `GITHUB_TOKEN` | Backstage Scaffolder GitHub token | `ghp_example_redacted` |
| `ARGOCD_AUTH_TOKEN` | Backstage ArgoCD plugin token | `eyJhbGciOiJIUzI1NiIs...` |
| `FAULT_INJECT_RATE` | Canary 503 fault injection ratio (`0.0`–`1.0`) | `0.35` |
| `FAULT_LATENCY_MS` | Artificial tail latency injection (ms) | `450` |

For step-by-step diagnostics using `hubble observe`, `kubectl argo rollouts`, and `kubectl describe workspace.tf.upbound.io`, see [docs/runbooks/networking-canary-troubleshooting.md](docs/runbooks/networking-canary-troubleshooting.md).
