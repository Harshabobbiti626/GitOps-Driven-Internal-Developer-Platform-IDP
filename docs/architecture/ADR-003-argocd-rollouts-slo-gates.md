# ADR-003: Argo Rollouts with Gateway API & Dual App+Network SLO Gates

- **Status**: Accepted
- **Date**: 2026-11-12
- **Owners**: Platform & SRE Team

## Context

Standard Kubernetes `Deployment` rolling updates only verify pod `readinessProbe` checks before shifting traffic. A newly deployed container can pass `/readyz` while still returning HTTP 500s under real payloads, suffering tail-latency regressions, or triggering Cilium L7/DNS policy drops due to changed outbound dependencies.

## Decision

Use **Argo Rollouts** integrated with:
1. **Kubernetes Gateway API Plugin (`argoproj-labs/gatewayAPI`)** to perform deterministic L7 traffic weight splits (`10% -> 35% -> 70% -> 100%`) plus optional header-based dark-launch testing (`X-Canary: true`).
2. **Multi-Signal `AnalysisTemplate` in Prometheus** combining:
   - **Application HTTP Success Rate** (`>= 99%` non-5xx responses).
   - **Application p99 Latency** (`<= 250ms` in Production).
   - **Cilium Hubble Network Drop Rate** (`hubble_drop_total` for the canary workload `<= 0.5/sec`), catching silent L3/L4/L7 policy drops or DNS failures immediately.

## Consequences

### Pros
- **Sub-Minute Automated Rollback**: Faulty canaries abort automatically without waiting for human pager response.
- **Full-Stack Regression Detection**: Catches both application exceptions and networking/CNI regressions (e.g., forgetting to declare a new outbound dependency in `CiliumNetworkPolicy`).

### Cons & Mitigations
- **Low-Traffic False Positives**: PromQL division by zero when QPS = 0 returns `NaN` (mitigated using `or vector(1)` / `or vector(0)` safe denominators in `AnalysisTemplate`).
- **Controller Plugin Dependency**: Requires installing the `gatewayAPI` Argo Rollouts plugin binary via `initContainer` or ConfigMap plugin URL (codified in `gitops/platform-addons/argo-rollouts/values.yaml`).

