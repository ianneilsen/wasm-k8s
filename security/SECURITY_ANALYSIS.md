# OpenFang Kubernetes Security Analysis

**Document Version:** 1.0
**Date:** 2026-02-27
**Scope:** Security analysis for deploying and managing the OpenFang Agent Operating System in a Kubernetes environment
**Classification:** Internal -- Restricted

---

## Table of Contents

1. [Executive Summary](#1-executive-summary)
2. [Container Security](#2-container-security)
3. [Kubernetes Security](#3-kubernetes-security)
4. [WASM-specific Security](#4-wasm-specific-security)
5. [Network Security](#5-network-security)
6. [Data Security](#6-data-security)
7. [Operational Security](#7-operational-security)
8. [Compliance and Governance](#8-compliance-and-governance)
9. [Threat Model](#9-threat-model)
10. [Appendices](#10-appendices)

---

## 1. Executive Summary

OpenFang is an open-source Agent Operating System built in Rust by RightNow-AI. It compiles to a single ~32MB binary, uses WebAssembly (WASM) internally as a security sandbox for executing tool code, and runs autonomous AI agents on schedules around the clock. Its dashboard is exposed on port 4200.

While OpenFang's internal architecture already provides significant security properties -- Rust's memory safety, a 16-layer security model, and WASM sandboxing with dual metering (fuel + epoch interruption) -- deploying it in a Kubernetes cluster introduces additional attack surface that must be addressed at the infrastructure level.

This document provides a comprehensive security analysis covering container hardening, Kubernetes-native controls, WASM-specific risks, network and data security, operational practices, compliance requirements, and a formal threat model.

**Key Findings:**

- The single-binary Rust architecture significantly reduces container attack surface.
- WASM sandboxing provides defense-in-depth but is not immune to sandbox escape vulnerabilities.
- The 24/7 autonomous agent execution model requires robust monitoring and kill-switch capabilities.
- The dashboard on port 4200 is a high-value target requiring strict access controls.
- Supply chain integrity for both the OpenFang binary and loaded WASM modules is critical.

---

## 2. Container Security

### 2.1 Image Scanning and Vulnerability Management

**Recommendations:**

- Integrate container image scanning into the CI/CD pipeline using tools such as Trivy, Grype, or Snyk Container.
- Scan images on every build and on a recurring schedule (at minimum daily) to catch newly disclosed CVEs.
- Define a vulnerability severity policy: block deployment of images with Critical or High severity CVEs that have available fixes.
- Maintain a vulnerability exception process for acknowledged risks with documented justification and expiry dates.

**OpenFang-specific considerations:**

Since OpenFang compiles to a single ~32MB Rust binary, the container image dependency tree is minimal compared to interpreted-language applications. This reduces the vulnerability surface but does not eliminate it -- the base image and any system libraries linked by the binary still require scanning.

```yaml
# Example Trivy scan in CI
- name: Scan image
  run: |
    trivy image --severity CRITICAL,HIGH --exit-code 1 \
      --ignore-unfixed \
      ghcr.io/rightnow-ai/openfang:${{ github.sha }}
```

### 2.2 Minimal Base Images and Distroless Considerations

**Recommendations:**

- Use a distroless or scratch base image. Since OpenFang is a statically compiled Rust binary, a `FROM scratch` or `gcr.io/distroless/static-debian12:nonroot` base is ideal.
- Avoid Alpine or Debian-based images unless specific system libraries are required at runtime.
- If a shell is needed for debugging, maintain a separate debug image variant that is never deployed to production.

**Example Dockerfile:**

```dockerfile
# Build stage
FROM rust:1.82-bookworm AS builder
WORKDIR /build
COPY . .
RUN cargo build --release --target x86_64-unknown-linux-musl

# Runtime stage
FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=builder /build/target/x86_64-unknown-linux-musl/release/openfang /openfang
USER 65534:65534
EXPOSE 4200
ENTRYPOINT ["/openfang"]
```

**Rationale:** A distroless image contains no package manager, no shell, and no extraneous utilities. This eliminates entire classes of post-exploitation activity (downloading additional tools, spawning reverse shells, privilege escalation via SUID binaries).

### 2.3 Image Signing and Verification

**Recommendations:**

- Sign all container images using Sigstore cosign (keyless mode with OIDC, or with a stored key pair).
- Enforce signature verification at admission time using a Kubernetes admission controller (Kyverno or OPA/Gatekeeper with cosign integration).
- Store signatures in the same OCI registry as the image or in a Rekor transparency log for auditability.

```bash
# Sign the image
cosign sign --key cosign.key ghcr.io/rightnow-ai/openfang:v1.0.0

# Verify at deployment time (Kyverno policy or manual check)
cosign verify --key cosign.pub ghcr.io/rightnow-ai/openfang:v1.0.0
```

**Policy enforcement example (Kyverno):**

```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: verify-openfang-image
spec:
  validationFailureAction: Enforce
  rules:
    - name: verify-signature
      match:
        any:
          - resources:
              kinds:
                - Pod
      verifyImages:
        - imageReferences:
            - "ghcr.io/rightnow-ai/openfang:*"
          attestors:
            - entries:
                - keys:
                    publicKeys: |-
                      -----BEGIN PUBLIC KEY-----
                      <cosign-public-key>
                      -----END PUBLIC KEY-----
```

### 2.4 Read-Only Root Filesystem

**Recommendations:**

- Set `readOnlyRootFilesystem: true` in the container's security context.
- Mount `emptyDir` volumes for any paths that require write access (temporary files, caches, WASM module staging).
- Explicitly enumerate all writable paths; deny all others.

```yaml
securityContext:
  readOnlyRootFilesystem: true
volumeMounts:
  - name: tmp
    mountPath: /tmp
  - name: wasm-cache
    mountPath: /var/lib/openfang/wasm-cache
volumes:
  - name: tmp
    emptyDir:
      sizeLimit: 64Mi
  - name: wasm-cache
    emptyDir:
      sizeLimit: 256Mi
```

### 2.5 Non-Root Execution

**Recommendations:**

- Run the container as a non-root user (UID >= 1000 or the distroless nonroot UID 65534).
- Set `runAsNonRoot: true` and specify explicit `runAsUser` / `runAsGroup` values.
- Ensure the OpenFang binary does not require root privileges for any operation (binding to port 4200 > 1024, so no privilege is needed).

```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 65534
  runAsGroup: 65534
```

### 2.6 Capability Dropping

**Recommendations:**

- Drop all Linux capabilities and add back only those explicitly required.
- OpenFang, as a single Rust binary serving HTTP on a high port and executing WASM, should require zero additional capabilities.

```yaml
securityContext:
  capabilities:
    drop:
      - ALL
    # add: [] -- intentionally empty; no capabilities needed
```

- Additionally set `allowPrivilegeEscalation: false` and consider setting a restrictive seccomp profile.

```yaml
securityContext:
  allowPrivilegeEscalation: false
  seccompProfile:
    type: RuntimeDefault
```

---

## 3. Kubernetes Security

### 3.1 Pod Security Standards (Restricted Profile)

**Recommendations:**

- Apply the Kubernetes Pod Security Standards at the **restricted** level to the OpenFang namespace.
- Use Pod Security Admission (PSA) labels on the namespace.

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: openfang
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: latest
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/audit-version: latest
    pod-security.kubernetes.io/warn: restricted
    pod-security.kubernetes.io/warn-version: latest
```

**Impact:** The restricted profile enforces:
- Running as non-root
- Dropping all capabilities
- Read-only root filesystem (recommended but not strictly enforced by PSA)
- Disallowing privilege escalation
- Disallowing host namespaces, host ports, and host paths
- Requiring a seccomp profile

All of these align with the container security recommendations in Section 2.

### 3.2 NetworkPolicy for Ingress/Egress Control

**Recommendations:**

- Deploy a default-deny NetworkPolicy for all ingress and egress in the OpenFang namespace.
- Explicitly allow only required traffic flows.

**Required traffic flows for OpenFang:**

| Direction | Source/Destination | Port | Purpose |
|-----------|-------------------|------|---------|
| Ingress | Ingress controller / API gateway | 4200/TCP | Dashboard access |
| Ingress | Prometheus | 9090/TCP (metrics) | Metrics scraping (if exposed) |
| Egress | External AI APIs (OpenAI, Anthropic, etc.) | 443/TCP | Agent LLM calls |
| Egress | Kubernetes DNS | 53/UDP, 53/TCP | DNS resolution |
| Egress | External tool endpoints | 443/TCP | Agent tool execution |

See `manifests/networkpolicy.yaml` for the full implementation.

### 3.3 RBAC -- Minimal Permissions for the ServiceAccount

**Recommendations:**

- Create a dedicated ServiceAccount for OpenFang pods.
- Do not bind the default ServiceAccount.
- Assign the minimum RBAC permissions required. OpenFang should generally need zero Kubernetes API access unless it manages cluster resources as part of agent tasks.
- If Kubernetes API access is needed, scope it to specific resources in the openfang namespace only.
- Disable automounting of the ServiceAccount token if Kubernetes API access is not required.

```yaml
automountServiceAccountToken: false
```

See `manifests/rbac.yaml` for the full RBAC configuration.

### 3.4 Secrets Management

**Recommendations:**

Secrets for OpenFang will include API keys for AI providers, database credentials, TLS certificates, and potentially agent-specific credentials.

**Tiered approach (in order of preference):**

1. **External secrets manager (Vault, AWS Secrets Manager, GCP Secret Manager):**
   - Use the external-secrets operator to sync secrets from an external vault into Kubernetes Secrets.
   - Secrets are never stored in Git.
   - Supports automatic rotation.

2. **Sealed Secrets (Bitnami):**
   - Encrypt secrets client-side before committing to Git.
   - Decrypted only inside the cluster by the sealed-secrets controller.
   - Suitable for GitOps workflows.

3. **Kubernetes Secrets with encryption at rest:**
   - Enable etcd encryption (EncryptionConfiguration) using aescbc or secretbox provider.
   - Least preferred option; secrets are still base64-encoded in manifests.

**Critical guidance:**
- Never store secrets in ConfigMaps, environment variables in pod specs committed to Git, or container images.
- Inject secrets as mounted volumes (not environment variables) where possible to avoid leakage in process listings and crash dumps.
- Implement secret rotation policies; use short-lived credentials where feasible.

### 3.5 Resource Quotas and LimitRanges

**Recommendations:**

- Apply ResourceQuota to the openfang namespace to prevent resource exhaustion.
- Apply LimitRange to set default and maximum resource requests/limits for containers.

**OpenFang resource considerations:**
- The ~32MB binary has a modest base memory footprint, but agent execution and WASM workloads can consume significant memory.
- CPU usage will spike during agent task execution.
- Ephemeral storage usage should be bounded (WASM module cache, temp files).

See `manifests/resource-quota.yaml` for the full ResourceQuota and LimitRange definitions.

### 3.6 PodDisruptionBudgets

**Recommendations:**

- Deploy a PodDisruptionBudget (PDB) to ensure availability during voluntary disruptions (node drains, cluster upgrades).
- For a single-replica deployment: `minAvailable: 1` (blocks voluntary eviction entirely) or accept brief downtime.
- For multi-replica deployments: `maxUnavailable: 1` to allow rolling updates while maintaining availability.

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: openfang-pdb
  namespace: openfang
spec:
  maxUnavailable: 1
  selector:
    matchLabels:
      app.kubernetes.io/name: openfang
```

**Consideration:** Since OpenFang runs agents on schedules 24/7, disruptions can cause missed agent executions. Implement graceful shutdown handling (SIGTERM) with a sufficient `terminationGracePeriodSeconds` to allow in-flight agent tasks to complete.

```yaml
spec:
  terminationGracePeriodSeconds: 120
```

---

## 4. WASM-specific Security

### 4.1 WASM Sandbox Escape Risks

**Analysis:**

OpenFang uses WASM as a security sandbox for executing tool code. WASM provides strong isolation by design: linear memory is bounds-checked, there is no direct access to the host filesystem or network, and the instruction set is minimal. However, sandbox escapes are not theoretical.

**Known risk areas:**

- **WASM runtime vulnerabilities:** Bugs in the WASM runtime (Wasmtime, Wasmer, etc.) can allow memory corruption or code execution on the host. These are analogous to VM escape vulnerabilities.
- **Host function interface:** Any host functions exposed to WASM modules (imports) represent an escape hatch. Overly permissive host functions undermine the sandbox.
- **JIT compiler bugs:** If the WASM runtime uses JIT compilation, JIT bugs can lead to native code execution outside the sandbox.

**Mitigations:**

1. Keep the WASM runtime dependency pinned and up to date. Subscribe to security advisories for the specific runtime OpenFang uses.
2. Audit all host functions exposed to WASM modules. Apply the principle of least privilege -- expose only the minimum API surface required.
3. Layer the WASM sandbox with Kubernetes-level isolation (seccomp, AppArmor/SELinux, namespaces) so that even if the WASM sandbox is escaped, the container sandbox must also be breached.
4. Consider running OpenFang pods on dedicated nodes with gVisor or Kata Containers for additional hypervisor-level isolation.

### 4.2 Resource Metering and Limits

**Analysis:**

OpenFang implements dual metering: fuel-based metering (instruction counting) and epoch-based interruption (wall-clock time limits). This is a robust approach to preventing runaway WASM execution.

**Recommendations:**

- Ensure fuel limits are configured conservatively and are adjustable per agent/tool.
- Set epoch interruption timeouts to prevent long-running WASM executions from blocking the scheduler.
- Monitor fuel consumption and epoch timeouts as operational metrics.
- Implement circuit breakers: if a specific WASM module repeatedly hits fuel or epoch limits, quarantine it for review.
- Complement WASM-level metering with Kubernetes resource limits (CPU, memory) as a backstop.

### 4.3 Memory Safety Considerations (Rust + WASM)

**Analysis:**

The combination of Rust (host) and WASM (guest) provides strong memory safety guarantees:

- **Rust host:** Memory-safe by default. No buffer overflows, use-after-free, or data races in safe Rust code. Unsafe blocks are the exception and should be audited.
- **WASM guest:** Linear memory is bounds-checked. A WASM module cannot access memory outside its own linear memory region.

**Residual risks:**

- `unsafe` blocks in the Rust codebase or its dependencies.
- Logical bugs that do not violate memory safety but cause security-relevant behavior (e.g., incorrect access control checks).
- Dependencies with known vulnerabilities (use `cargo audit` to detect).

**Recommendations:**

- Run `cargo audit` in CI to detect known vulnerabilities in Rust dependencies.
- Minimize use of `unsafe` in the codebase; require code review for all unsafe blocks.
- Use `cargo-deny` to enforce dependency policies (license, vulnerability, source).

### 4.4 WASI Capability Restrictions

**Analysis:**

If OpenFang exposes WASI (WebAssembly System Interface) to tool modules, the pre-opened directories and capabilities granted to WASM modules must be strictly controlled.

**Recommendations:**

- Grant the minimum WASI capabilities required by each tool module.
- Pre-open only specific directories needed for the tool, not the entire filesystem.
- Deny network access from WASI unless explicitly required (WASI networking proposals are still evolving).
- Log all WASI capability grants for audit purposes.
- Implement an allowlist of WASI functions per tool module rather than a denylist.

```
# Example: restrictive WASI configuration
[wasi]
  inherit_stdin = false
  inherit_stdout = true
  inherit_stderr = true
  preopened_dirs = ["/sandbox/tool-data::/data"]
  env = []
  # No network access
  # No clock access beyond monotonic
```

### 4.5 Supply Chain Security for WASM Modules

**Analysis:**

WASM modules loaded by OpenFang for tool execution represent a critical supply chain risk. A malicious or compromised WASM module, even within the sandbox, can:

- Exfiltrate data passed to it as input (via allowed I/O channels).
- Produce incorrect or malicious output that the agent acts upon.
- Consume excessive resources (denial of service).

**Recommendations:**

1. **Module registry:** Maintain a curated, private registry of approved WASM modules. Do not allow agents to load arbitrary modules from the internet.
2. **Module signing:** Sign all WASM modules and verify signatures before loading.
3. **Module scanning:** Scan WASM modules for known malicious patterns (e.g., using wasm-tools or custom static analysis).
4. **Content hashing:** Pin WASM modules by content hash (SHA-256) rather than by tag or version.
5. **Review process:** Require human review and approval before adding new WASM modules to the registry.
6. **SBOM for modules:** Generate and maintain a Software Bill of Materials for each WASM module.

---

## 5. Network Security

### 5.1 TLS/mTLS for All Communications

**Recommendations:**

- Terminate TLS at the ingress controller for the dashboard (port 4200).
- Use mTLS for all pod-to-pod communication within the cluster.
- If OpenFang communicates with external AI APIs, ensure TLS certificate validation is strict (no skipping certificate verification).
- Use TLS 1.3 where possible; minimum TLS 1.2.
- Rotate TLS certificates automatically using cert-manager.

```yaml
# cert-manager Certificate for the dashboard
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: openfang-dashboard-tls
  namespace: openfang
spec:
  secretName: openfang-dashboard-tls
  issuerRef:
    name: letsencrypt-prod
    kind: ClusterIssuer
  dnsNames:
    - openfang.example.com
  duration: 2160h    # 90 days
  renewBefore: 720h  # 30 days
```

### 5.2 Service Mesh Considerations (Istio/Linkerd)

**Recommendations:**

- Deploy a service mesh to provide transparent mTLS, traffic observability, and fine-grained access control.
- **Linkerd** is preferred for lower resource overhead and simpler operation. **Istio** is preferred if advanced traffic management (fault injection, traffic mirroring) is required.
- Use mesh-level authorization policies to control which services can communicate with OpenFang.

**Istio AuthorizationPolicy example:**

```yaml
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: openfang-access
  namespace: openfang
spec:
  selector:
    matchLabels:
      app.kubernetes.io/name: openfang
  action: ALLOW
  rules:
    - from:
        - source:
            principals:
              - "cluster.local/ns/ingress/sa/ingress-gateway"
      to:
        - operation:
            ports: ["4200"]
    - from:
        - source:
            principals:
              - "cluster.local/ns/monitoring/sa/prometheus"
      to:
        - operation:
            ports: ["9090"]
```

### 5.3 Ingress Security (WAF, Rate Limiting)

**Recommendations:**

- Deploy a Web Application Firewall (WAF) in front of the OpenFang dashboard. Options include ModSecurity with the OWASP Core Rule Set, AWS WAF, or Cloudflare WAF.
- Implement rate limiting on the ingress to prevent brute-force attacks and API abuse.
- Require authentication before reaching the dashboard (use an OAuth2 proxy or the ingress controller's auth annotations).
- Set security headers (Content-Security-Policy, X-Frame-Options, Strict-Transport-Security).

```yaml
# NGINX Ingress example with rate limiting and auth
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: openfang-dashboard
  namespace: openfang
  annotations:
    nginx.ingress.kubernetes.io/rate-limit: "30"
    nginx.ingress.kubernetes.io/rate-limit-window: "1m"
    nginx.ingress.kubernetes.io/auth-url: "https://auth.example.com/oauth2/auth"
    nginx.ingress.kubernetes.io/auth-signin: "https://auth.example.com/oauth2/start"
    nginx.ingress.kubernetes.io/configuration-snippet: |
      more_set_headers "X-Frame-Options: DENY";
      more_set_headers "X-Content-Type-Options: nosniff";
      more_set_headers "Strict-Transport-Security: max-age=31536000; includeSubDomains";
      more_set_headers "Content-Security-Policy: default-src 'self'";
spec:
  ingressClassName: nginx
  tls:
    - hosts:
        - openfang.example.com
      secretName: openfang-dashboard-tls
  rules:
    - host: openfang.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: openfang
                port:
                  number: 4200
```

### 5.4 DNS Security

**Recommendations:**

- Use CoreDNS with DNSSEC validation enabled if the cluster's DNS resolves external domains.
- Restrict DNS egress in NetworkPolicy to only the cluster DNS service (kube-dns/CoreDNS).
- Monitor DNS queries from the OpenFang namespace for anomalous patterns (DNS tunneling, excessive NXDOMAIN responses).
- Consider using DNS-over-HTTPS (DoH) or DNS-over-TLS (DoT) for external DNS resolution to prevent DNS spoofing.

---

## 6. Data Security

### 6.1 Encryption at Rest (PV Encryption)

**Recommendations:**

- Enable encryption at the storage layer for all PersistentVolumes used by OpenFang.
- On cloud providers, use provider-managed encryption (e.g., AWS EBS encryption with KMS, GCP PD encryption with CMEK).
- On bare metal, use LUKS encryption for block devices or an encrypted StorageClass.
- Enable etcd encryption for Kubernetes Secrets (see Section 3.4).

```yaml
# StorageClass with encryption (AWS example)
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: openfang-encrypted
provisioner: ebs.csi.aws.com
parameters:
  encrypted: "true"
  kmsKeyId: "arn:aws:kms:us-east-1:123456789:key/abcd-1234"
  type: gp3
reclaimPolicy: Retain
volumeBindingMode: WaitForFirstConsumer
```

### 6.2 Encryption in Transit

**Recommendations:**

- All communication channels must be encrypted in transit (covered in Section 5.1).
- Verify that OpenFang's connections to external AI APIs use TLS with certificate validation.
- If agents communicate with internal databases, use TLS for database connections.
- Use encrypted communication for log shipping (Fluentd/Fluent Bit with TLS, or HTTPS endpoints).

### 6.3 Backup and Disaster Recovery

**Recommendations:**

- Back up OpenFang's persistent data (agent configurations, schedules, execution history) using Velero or a similar Kubernetes backup tool.
- Define Recovery Point Objective (RPO) and Recovery Time Objective (RTO) based on business requirements.
- Test backup restoration procedures on a regular schedule (at minimum quarterly).
- Store backups in a separate cloud account or region to protect against region-wide failures.
- Encrypt backups at rest and in transit.

**Suggested targets:**
- RPO: 1 hour (for agent configuration data)
- RTO: 4 hours (for full service restoration)

### 6.4 Data Classification for Agent Workloads

**Analysis:**

OpenFang agents may process data of varying sensitivity levels depending on the use case. A data classification framework is necessary.

**Classification levels:**

| Level | Label | Description | Handling Requirements |
|-------|-------|-------------|----------------------|
| 1 | Public | Non-sensitive, publicly available data | Standard controls |
| 2 | Internal | Internal business data | Access control, encryption in transit |
| 3 | Confidential | PII, financial data, API keys | Encryption at rest and in transit, audit logging, access review |
| 4 | Restricted | Highly sensitive (credentials, tokens, regulated data) | All of Level 3 + additional isolation, DLP, strict RBAC |

**Recommendations:**

- Label agent workloads with their data classification level.
- Enforce that agents processing Level 3+ data run on dedicated node pools with enhanced security controls.
- Implement Data Loss Prevention (DLP) scanning on agent outputs if they handle PII or other regulated data.
- Ensure agent execution logs do not contain sensitive data (redact API keys, PII).

---

## 7. Operational Security

### 7.1 Logging and Auditing

**Recommendations:**

**Application-level logging:**
- Configure OpenFang to emit structured JSON logs.
- Log all agent lifecycle events: creation, scheduling, execution start/end, errors, tool invocations.
- Log all dashboard access: authentication attempts, configuration changes, agent modifications.
- Redact sensitive data from logs (API keys, PII, credentials).

**Kubernetes audit logging:**
- Enable Kubernetes audit logging with a policy that captures all requests to the openfang namespace.
- Log ServiceAccount token usage, secret access, and RBAC permission checks.

**SIEM integration:**
- Ship logs to a centralized SIEM (Splunk, Elastic, Datadog, or similar).
- Create correlation rules for:
  - Multiple failed authentication attempts to the dashboard.
  - Unusual agent execution patterns (frequency, duration, resource consumption).
  - WASM module loading from unexpected sources.
  - Network connections to unexpected external destinations.

```yaml
# Kubernetes audit policy snippet for OpenFang namespace
apiVersion: audit.k8s.io/v1
kind: Policy
rules:
  - level: RequestResponse
    namespaces: ["openfang"]
    verbs: ["create", "update", "patch", "delete"]
    resources:
      - group: ""
        resources: ["secrets", "configmaps", "pods"]
  - level: Metadata
    namespaces: ["openfang"]
    verbs: ["get", "list", "watch"]
```

### 7.2 Monitoring and Alerting

**Recommendations:**

- Deploy Prometheus and Grafana for metrics collection and visualization.
- Collect the following metrics categories:

| Category | Metrics | Alert Threshold |
|----------|---------|-----------------|
| Pod health | Restart count, OOMKill events, CrashLoopBackOff | Restart count > 3 in 5 minutes |
| Resource usage | CPU, memory, ephemeral storage | > 80% of limit for sustained period |
| Agent execution | Execution count, success/failure rate, duration | Failure rate > 10%, duration > 2x p95 |
| WASM metering | Fuel consumption, epoch timeouts | Timeout rate > 5% |
| Dashboard | Request rate, error rate, latency | 5xx rate > 1%, p99 latency > 5s |
| Network | Connection count, bandwidth, DNS failures | DNS failure rate > 1% |

- Implement a dead-man's switch alert: if no agent execution metrics are received for a configured period, alert on the possibility that OpenFang is down.

### 7.3 Incident Response Procedures

**Recommendations:**

Define runbooks for the following incident scenarios:

1. **WASM sandbox escape detected:**
   - Immediately isolate the affected pod (delete pod, cordon node).
   - Quarantine the WASM module that triggered the escape.
   - Capture forensic data (pod logs, node-level audit logs, memory dump if available).
   - Notify the security team and OpenFang maintainers.
   - Assess blast radius (what data or systems did the compromised pod have access to?).

2. **Dashboard compromise:**
   - Revoke all active sessions.
   - Rotate all API keys and secrets accessible from the dashboard.
   - Review audit logs for unauthorized changes.
   - Temporarily disable dashboard access until the vulnerability is patched.

3. **Malicious agent behavior:**
   - Terminate the agent execution immediately (kill the pod if necessary).
   - Review the agent's configuration, schedule, and tool access.
   - Check for data exfiltration by reviewing egress logs.
   - Implement additional egress restrictions if exfiltration is confirmed.

4. **Supply chain compromise (compromised image or WASM module):**
   - Halt all deployments.
   - Identify all clusters/namespaces running the compromised artifact.
   - Roll back to the last known-good version.
   - Verify image/module integrity using signatures and content hashes.
   - Conduct a thorough review of what the compromised artifact had access to.

**Kill switch:** Maintain a NetworkPolicy that can be applied to immediately block all egress from the OpenFang namespace (except DNS) as an emergency containment measure.

```yaml
# Emergency kill switch -- blocks all egress except DNS
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: openfang-emergency-killswitch
  namespace: openfang
spec:
  podSelector: {}
  policyTypes:
    - Egress
  egress:
    - to: []
      ports:
        - protocol: UDP
          port: 53
```

### 7.4 Update/Patch Management Strategy

**Recommendations:**

- Track OpenFang releases from the GitHub repository (https://github.com/RightNow-AI/openfang).
- Subscribe to security advisories for OpenFang and its dependencies.
- Establish a patch cadence:
  - **Critical security patches:** Apply within 24 hours.
  - **High severity patches:** Apply within 7 days.
  - **Routine updates:** Apply within 30 days, after testing in a staging environment.
- Use a blue/green or canary deployment strategy to minimize risk during updates.
- Maintain the ability to rapidly roll back to the previous version.
- Automate dependency updates using Dependabot or Renovate for the deployment repository.

---

## 8. Compliance and Governance

### 8.1 Supply Chain Security (SBOM, SLSA)

**Recommendations:**

- Generate a Software Bill of Materials (SBOM) for every OpenFang release in SPDX or CycloneDX format.
- Include SBOMs for WASM modules as well.
- Target SLSA Level 3 for the build pipeline:
  - Source: version controlled with two-party review.
  - Build: performed on a hosted, ephemeral build platform.
  - Provenance: non-falsifiable, generated by the build service.
  - Dependencies: declared and pinned.

```bash
# Generate SBOM using syft
syft ghcr.io/rightnow-ai/openfang:v1.0.0 -o spdx-json > openfang-sbom.spdx.json

# Attach SBOM to the image using cosign
cosign attach sbom --sbom openfang-sbom.spdx.json ghcr.io/rightnow-ai/openfang:v1.0.0
```

### 8.2 Policy Enforcement (OPA/Gatekeeper, Kyverno)

**Recommendations:**

Deploy a policy engine to enforce security invariants at admission time. Choose one of:

- **Kyverno:** Kubernetes-native, YAML-based policies, easier to adopt.
- **OPA/Gatekeeper:** More powerful, Rego-based, better for complex logic.

**Key policies to enforce:**

| Policy | Description |
|--------|-------------|
| Image registry restriction | Only allow images from approved registries |
| Image signature verification | Require cosign signature on all images |
| No privileged containers | Block privileged: true |
| No host namespaces | Block hostNetwork, hostPID, hostIPC |
| Resource limits required | All containers must specify resource limits |
| No latest tag | Block :latest image tags |
| Read-only root filesystem | Require readOnlyRootFilesystem: true |
| Non-root user | Require runAsNonRoot: true |
| No NodePort services | Block NodePort service type in production |
| Label requirements | Require app.kubernetes.io labels |

### 8.3 CIS Kubernetes Benchmarks

**Recommendations:**

- Run the CIS Kubernetes Benchmark using kube-bench on all cluster nodes.
- Address all findings rated "FAIL" for the relevant benchmark level.
- Key benchmark areas relevant to OpenFang:

| CIS Section | Area | Priority |
|-------------|------|----------|
| 1.x | Control Plane Components | Critical |
| 2.x | etcd | Critical |
| 3.x | Control Plane Configuration | High |
| 4.x | Worker Nodes | High |
| 5.1 | RBAC and Service Accounts | Critical |
| 5.2 | Pod Security Standards | Critical |
| 5.3 | Network Policies and CNI | High |
| 5.7 | General Policies | Medium |

- Schedule recurring kube-bench scans (weekly) and alert on regressions.

### 8.4 SOC2 / GDPR Considerations for Agent Data

**SOC2 considerations:**

- **Availability:** PodDisruptionBudgets, multi-replica deployment, health checks, and monitoring ensure service availability.
- **Security:** The controls documented in this analysis address the security trust service criteria.
- **Confidentiality:** Data classification (Section 6.4), encryption (Sections 6.1, 6.2), and access controls address confidentiality.
- **Processing Integrity:** Agent execution logging, dual metering, and output validation address processing integrity.
- **Privacy:** Data minimization in agent design, PII redaction in logs, and data retention policies.

**GDPR considerations:**

- If OpenFang agents process personal data of EU residents:
  - Implement data minimization in agent configurations.
  - Support data subject access requests (DSAR) -- ability to identify and export all data processed by agents for a given data subject.
  - Support the right to erasure -- ability to delete all data associated with a data subject from agent storage and logs.
  - Maintain records of processing activities (Article 30) for each agent that processes personal data.
  - Conduct a Data Protection Impact Assessment (DPIA) if agents perform automated decision-making.
  - Ensure data residency requirements are met (use region-specific clusters if necessary).

---

## 9. Threat Model

### 9.1 Attack Surface Analysis

```
                        EXTERNAL
                           |
                    [Internet/Users]
                           |
                    +------v------+
                    |   Ingress   |  (WAF, TLS termination, auth)
                    +------+------+
                           |
                    +------v------+
                    |  Dashboard  |  Port 4200
                    |  (OpenFang) |
                    +------+------+
                           |
              +------------+------------+
              |                         |
     +--------v--------+     +---------v---------+
     |  Agent Scheduler |     |  WASM Runtime     |
     |  (Internal)      |     |  (Tool Execution) |
     +--------+---------+     +---------+---------+
              |                         |
     +--------v--------+     +---------v---------+
     |  External APIs   |     |  WASM Modules     |
     |  (AI Providers)  |     |  (Tool Code)      |
     +-----------------+     +-------------------+
```

**Attack surface components:**

1. **Dashboard (Port 4200):** Web interface, highest exposure to external attackers.
2. **WASM Runtime:** Executes untrusted or semi-trusted tool code.
3. **External API Connections:** Outbound connections to AI providers and tool endpoints.
4. **WASM Module Supply Chain:** Source and integrity of loaded WASM modules.
5. **Container Image Supply Chain:** Source and integrity of the OpenFang container image.
6. **Kubernetes API:** If the ServiceAccount has any cluster permissions.
7. **Persistent Storage:** Agent configuration, schedules, execution history.
8. **Secrets:** API keys, credentials stored in Kubernetes Secrets.

### 9.2 Key Threat Vectors

| ID | Threat | Category |
|----|--------|----------|
| T1 | Unauthorized access to the dashboard via credential theft or brute force | Authentication |
| T2 | WASM sandbox escape leading to container-level code execution | Sandbox Escape |
| T3 | Malicious WASM module loaded via supply chain compromise | Supply Chain |
| T4 | Agent exfiltrating sensitive data to unauthorized external endpoints | Data Exfiltration |
| T5 | Denial of service via resource exhaustion (CPU, memory, WASM fuel) | Availability |
| T6 | Container image compromise (backdoored image in registry) | Supply Chain |
| T7 | Kubernetes API abuse via overly permissive RBAC | Privilege Escalation |
| T8 | Man-in-the-middle attack on unencrypted communications | Network |
| T9 | Secrets exposure via misconfigured RBAC, leaked logs, or etcd access | Credential Theft |
| T10 | Compromised AI provider returning malicious instructions to agents | Prompt Injection |
| T11 | Lateral movement from compromised OpenFang pod to other cluster workloads | Lateral Movement |
| T12 | Insider threat: malicious agent configuration by authorized user | Insider Threat |

### 9.3 Risk Matrix (Likelihood x Impact)

**Likelihood scale:** 1 (Rare) -- 2 (Unlikely) -- 3 (Possible) -- 4 (Likely) -- 5 (Almost Certain)
**Impact scale:** 1 (Negligible) -- 2 (Minor) -- 3 (Moderate) -- 4 (Major) -- 5 (Severe)

| Threat ID | Threat | Likelihood | Impact | Risk Score | Risk Level |
|-----------|--------|------------|--------|------------|------------|
| T1 | Dashboard unauthorized access | 3 | 4 | 12 | **High** |
| T2 | WASM sandbox escape | 2 | 5 | 10 | **High** |
| T3 | Malicious WASM module (supply chain) | 2 | 4 | 8 | **Medium** |
| T4 | Agent data exfiltration | 3 | 4 | 12 | **High** |
| T5 | Resource exhaustion DoS | 3 | 3 | 9 | **Medium** |
| T6 | Container image compromise | 2 | 5 | 10 | **High** |
| T7 | Kubernetes API abuse | 2 | 4 | 8 | **Medium** |
| T8 | MITM on communications | 2 | 3 | 6 | **Medium** |
| T9 | Secrets exposure | 3 | 5 | 15 | **Critical** |
| T10 | Prompt injection via AI provider | 3 | 3 | 9 | **Medium** |
| T11 | Lateral movement | 2 | 4 | 8 | **Medium** |
| T12 | Insider threat (malicious agent) | 2 | 4 | 8 | **Medium** |

**Risk level thresholds:** Critical (15-25), High (10-14), Medium (5-9), Low (1-4)

### 9.4 Mitigation Strategies

| Threat ID | Risk Level | Primary Mitigations | Residual Risk |
|-----------|------------|---------------------|---------------|
| T1 | High | OAuth2/OIDC authentication, MFA, rate limiting, WAF, audit logging | Low |
| T2 | High | Keep WASM runtime updated, seccomp/AppArmor, gVisor/Kata, minimal host functions | Medium |
| T3 | Medium | Module signing, content hashing, private registry, review process | Low |
| T4 | High | Egress NetworkPolicy, DNS monitoring, DLP scanning, audit logging | Medium |
| T5 | Medium | Resource quotas, LimitRanges, WASM dual metering, HPA with limits | Low |
| T6 | High | Image signing (cosign), admission controller verification, SBOM, SLSA | Low |
| T7 | Medium | Minimal RBAC, disable SA token automount, audit logging | Low |
| T8 | Medium | mTLS (service mesh), TLS 1.3, certificate pinning | Low |
| T9 | Critical | External secrets manager, encryption at rest, strict RBAC on secrets, rotation | Medium |
| T10 | Medium | Output validation, human-in-the-loop for sensitive actions, output sanitization | Medium |
| T11 | Medium | NetworkPolicy isolation, dedicated namespace, node affinity, mesh authorization | Low |
| T12 | Medium | Change approval workflows, audit logging, anomaly detection, RBAC separation | Low |

---

## 10. Appendices

### Appendix A: Supporting Manifests

The following Kubernetes manifests are provided in the `manifests/` directory:

- `networkpolicy.yaml` -- Default-deny and allow-list NetworkPolicies
- `podsecuritypolicy.yaml` -- Namespace configuration with Pod Security Admission labels
- `rbac.yaml` -- ServiceAccount and minimal RBAC bindings
- `resource-quota.yaml` -- ResourceQuota and LimitRange for the namespace

### Appendix B: Security Checklist

Pre-deployment security checklist:

- [ ] Container image scanned with no Critical/High unfixed CVEs
- [ ] Container image signed with cosign
- [ ] Distroless or scratch base image used
- [ ] Non-root user configured (runAsUser, runAsNonRoot)
- [ ] All capabilities dropped
- [ ] Read-only root filesystem enabled
- [ ] Pod Security Standards (restricted) enforced on namespace
- [ ] NetworkPolicy deployed (default-deny with allowlist)
- [ ] RBAC configured with minimal permissions
- [ ] ServiceAccount token automount disabled (if API access not needed)
- [ ] Secrets stored in external secrets manager (not plaintext in Git)
- [ ] Resource quotas and limits configured
- [ ] PodDisruptionBudget deployed
- [ ] TLS/mTLS configured for all communications
- [ ] Ingress WAF and rate limiting enabled
- [ ] Authentication required for dashboard access
- [ ] Structured logging configured with SIEM integration
- [ ] Monitoring and alerting configured
- [ ] Incident response runbooks documented and tested
- [ ] WASM module registry configured with signing
- [ ] SBOM generated and attached to image
- [ ] Backup and disaster recovery tested
- [ ] CIS Kubernetes benchmark passing

### Appendix C: References

- [OpenFang GitHub Repository](https://github.com/RightNow-AI/openfang)
- [Kubernetes Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
- [CIS Kubernetes Benchmark](https://www.cisecurity.org/benchmark/kubernetes)
- [Sigstore cosign](https://docs.sigstore.dev/cosign/overview/)
- [SLSA Framework](https://slsa.dev/)
- [NIST SP 800-190: Container Security Guide](https://csrc.nist.gov/publications/detail/sp/800-190/final)
- [WebAssembly Security Model](https://webassembly.org/docs/security/)
- [OWASP Kubernetes Security Cheat Sheet](https://cheatsheetseries.owasp.org/cheatsheets/Kubernetes_Security_Cheat_Sheet.html)

---

*This document should be reviewed and updated quarterly or whenever significant changes are made to the OpenFang deployment architecture.*
