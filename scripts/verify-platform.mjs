#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import assert from "node:assert/strict";

const root = process.cwd();
const read = (rel) => fs.readFileSync(path.join(root, rel), "utf8");
const exists = (rel) => fs.existsSync(path.join(root, rel));

const checks = [];
function check(name, fn) {
  try {
    fn();
    checks.push({ name, ok: true });
    console.log(`PASS | ${name}`);
  } catch (err) {
    checks.push({ name, ok: false, error: err.message });
    console.error(`FAIL | ${name}: ${err.message}`);
  }
}

// 1. JSON Schema & Service Descriptor Validation
check("Helm values.schema.json & service.json parse cleanly", () => {
  JSON.parse(read("charts/golden-service/values.schema.json"));
  const svc = JSON.parse(read("gitops/environments/services/payments-edge/service.json"));
  assert.equal(svc.serviceName, "payments-edge");
  assert.equal(svc.namespace, "payments");
});

// 2. Backstage -> ArgoCD GitOps Onboarding Seam
check("Backstage template targetPath matches ArgoCD Git File Generator path", () => {
  const tpl = read("backstage/templates/microservice-api/template.yaml");
  const appset = read("gitops/bootstrap/workloads-appset.yaml");
  assert.match(tpl, /targetPath:\s*"gitops\/environments\/services\/\$\{\{ parameters\.serviceName \}\}"/);
  assert.match(appset, /path:\s*"gitops\/environments\/services\/\*\/service\.json"/);
  assert.ok(exists("backstage/templates/microservice-api/skeleton/gitops-onboarding/service.json"));
  assert.ok(exists("backstage/templates/microservice-api/skeleton/gitops-onboarding/staging.yaml"));
  assert.ok(exists("backstage/templates/microservice-api/skeleton/gitops-onboarding/production.yaml"));
  assert.ok(exists("backstage/templates/microservice-api/skeleton/cmd/server/main.go"));
});

// 3. ArgoCD Platform Addons & Kyverno Split Seam
check("ArgoCD platform-addons-appset has valid valuesPaths, deterministic releaseName, and mgmt+workload Kyverno", () => {
  const addons = read("gitops/bootstrap/platform-addons-appset.yaml");
  assert.doesNotMatch(addons, /valuesPath:\s*""/);
  assert.match(addons, /releaseName:\s*"\{\{addon\}\}"/);
  assert.match(addons, /path:\s*gitops\/platform-addons\/kyverno-policies\/mgmt/);
  assert.match(addons, /path:\s*gitops\/platform-addons\/kyverno-policies\/workload/);
  assert.ok(exists("gitops/platform-addons/kyverno/values.yaml"));
  assert.ok(exists("gitops/platform-addons/kyverno-policies/mgmt/crossplane-policies.yaml"));
  assert.ok(exists("gitops/platform-addons/kyverno-policies/workload/networking-policies.yaml"));
});

// 4. Gateway API TLS + Cilium LB IPAM Seam
check("Gateway API TLS secret & Cilium LB IPAM configured in kind-up.sh", () => {
  const gw = read("gitops/platform-addons/gateway-api/gateways.yaml");
  const kindUp = read("scripts/kind-up.sh");
  assert.match(gw, /name:\s*platform-wildcard-tls/);
  assert.match(kindUp, /create secret tls platform-wildcard-tls/);
  assert.match(kindUp, /kind-lb-ipam\.yaml/);
  assert.ok(exists("gitops/platform-addons/cilium/kind-lb-ipam.yaml"));
});

// 5. Helm Naming, ServiceMonitor Deduplication & AnalysisTemplate PromQL Seam
check("Golden Service Chart avoids double-scraping and aligns Prometheus URL & Rollout naming", () => {
  const helpers = read("charts/golden-service/templates/_helpers.tpl");
  const svcs = read("charts/golden-service/templates/services.yaml");
  const sm = read("charts/golden-service/templates/servicemonitor.yaml");
  const vals = read("charts/golden-service/values.yaml");
  const analysis = read("charts/golden-service/templates/analysis-template.yaml");
  const sim = read("scripts/simulate-canary.sh");

  assert.doesNotMatch(helpers, /printf "%s-%s" \.Release\.Name \$name/);
  assert.match(svcs, /platform\.idp\.io\/metrics-target:\s*"true"/);
  assert.match(sm, /platform\.idp\.io\/metrics-target:\s*"true"/);
  assert.match(sm, /honorLabels:\s*true/);
  assert.match(vals, /prometheus-kube-prometheus-prometheus\.monitoring\.svc\.cluster\.local:9090/);
  assert.match(analysis, /hubble_drop_total/);
  assert.match(sim, /patch rollout "\$RELEASE"/);
  assert.match(sim, /cilium-gateway-platform-gateway\.gateway-system\.svc\.cluster\.local/);
});

// 6. Crossplane -> Terraform Dynamic VPC Tag Lookup & Non-Overlapping CIDRs
check("Crossplane Claims use non-overlapping CIDRs and optional dynamic VPC tag resolution", () => {
  const staging = read("infrastructure/crossplane/claims/staging/infra-claims.yaml");
  const prod = read("infrastructure/crossplane/claims/production/infra-claims.yaml");
  const tfRds = read("infrastructure/terraform-modules/private-rds/main.tf");
  const comp = read("infrastructure/crossplane/compositions/xservicedatabase-aws-tf.yaml");

  assert.match(staging, /vpcCidr:\s*10\.20\.0\.0\/16/);
  assert.match(prod, /vpcCidr:\s*10\.30\.0\.0\/16/);
  assert.doesNotMatch(staging, /placeholder/);
  assert.doesNotMatch(prod, /placeholder/);
  assert.match(tfRds, /data "aws_vpc" "fabric"/);
  assert.match(tfRds, /data "aws_subnets" "isolated_db"/);
  assert.match(comp, /fromFieldPath:\s*Optional/);
});

const failed = checks.filter((c) => !c.ok);
console.log(`\nSummary: ${checks.length - failed.length}/${checks.length} contract checks passed.`);
if (failed.length > 0) process.exit(1);

