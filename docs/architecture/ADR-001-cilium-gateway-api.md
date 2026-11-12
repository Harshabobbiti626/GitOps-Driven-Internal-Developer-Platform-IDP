# ADR-001: Cilium eBPF CNI & Kubernetes Gateway API Over kube-proxy + Legacy Ingress

- **Status**: Accepted
- **Date**: 2026-11-12
- **Owners**: Platform & Networking Architecture Team

## Context

Traditional Kubernetes clusters rely on `iptables`-based `kube-proxy` for Service routing, vendor-annotated `Ingress` resources for North-South HTTP routing, and permissive flat networking where any pod can communicate with any other pod. At scale, this creates:

1. **O(n) Conntrack & iptables Overhead**: Service routing latency degrades linearly as cluster Services scale.
2. **Lack of Role Separation in Ingress**: Developers embed TLS, timeout, and WAF annotations directly on `Ingress` objects, creating security drift and conflicting controller behaviors.
3. **Opaque L4/L7 Failures**: Standard `NetworkPolicy` lacks L7 HTTP awareness, DNS-FQDN matching, and real-time drop telemetry.

## Decision

1. **Adopt Cilium CNI in strict `kubeProxyReplacement: true` mode** with **Hubble** metrics and **WireGuard** transparent pod-to-pod encryption.
2. **Standardize on Kubernetes Gateway API (`gateway.networking.k8s.io/v1`)** via Cilium's Gateway controller:
   - `GatewayClass` and `Gateway` live in `gateway-system`, owned exclusively by Platform NetOps.
   - Application teams deploy `HTTPRoute` resources via the `golden-service` Helm chart, attaching only to namespaces labeled `shared-gateway-access: "true"`.
3. **Enforce Zero-Trust `CiliumNetworkPolicy`** per microservice with default-deny ingress/egress, L7 HTTP path/method filtering, and DNS-aware `toFQDNs` egress rules.

## Consequences

### Pros
- **O(1) eBPF Service Lookup**: Predictable tail latency without iptables reload storms.
- **Built-in L7 Traffic Splitting**: Native `HTTPRoute` weighted `backendRefs` power Argo Rollouts canary shifting without installing a separate heavy sidecar mesh.
- **Packet-to-Process Observability**: Hubble exports Prometheus metrics (`hubble_drop_total`, `hubble_http_requests_total`, `hubble_dns_queries_total`) used directly as canary rollback signals.

### Cons & Mitigations
- **Kernel & Cloud Compatibility**: Requires Linux kernel >= 5.10 for full eBPF/WireGuard support (mitigated by standardized EKS Bottlerocket / KinD node images).
- **Strict Policy Lockout Risk**: Default-deny `CiliumNetworkPolicy` can break DNS or Prometheus scraping if misconfigured (mitigated by templating mandatory `kube-dns`, `gateway-system`, and `monitoring` allowlists inside `charts/golden-service`).

## Alternatives Considered

- **Calico + NGINX Ingress**: Mature, but lacks native eBPF L7 HTTP/DNS telemetry and relies on `Ingress` annotations for traffic splitting.
- **Istio Sidecar Mesh**: Rich L7 control, but introduces per-pod Envoy sidecar CPU/memory overhead and operational complexity unnecessary when Cilium eBPF + Gateway API already satisfies mTLS, L7 routing, and telemetry.

