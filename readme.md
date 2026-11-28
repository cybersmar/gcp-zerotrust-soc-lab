# GCP Zero-Trust SOC & Detection-as-Code Lab

![SecOps CI](https://github.com/<YOUR_GITHUB_USER>/gcp-zerotrust-soc-lab/actions/workflows/secops-ci.yml/badge.svg)

This repository implements a production-style, Zero-Trust Security Operations Center (SOC) in Google Cloud Platform (GCP), isolating a private Splunk Enterprise SIEM (`splunk-core`) and MISP threat intelligence platform (`misp-core`) behind tag-based VPC micro-segmentation, Cloud NAT, and Identity-Aware Proxy (IAP) tunnels with zero public administrative ports. Following Detection-as-Code and Infrastructure-as-Code principles, Linux hardening, Splunk Universal Forwarder mTLS telemetry, YARA file scanning, CIM-normalized log parsing, and MITRE ATT&CK-mapped Sigma rules are version-controlled and automated via Ansible, Python, and `pySigma`. Every infrastructure and detection change is validated through an automated GitHub Actions CI/CD pipeline enforcing secret scanning (Gitleaks), `ansible-lint`, Python regex unit tests (`pytest`), and automated Sigma-to-Splunk compilation before merging to `main`.

---

## Zero-Trust Architecture

<!-- Once exported from docs/architecture.mmd, you may also display the static PNG: -->
<!-- ![GCP Zero-Trust SOC Architecture](docs/architecture.png) -->

```mermaid
flowchart TB
    Internet(["Internet<br/>Public Visitors & Scanners"])
    Admin(["Admin Workstation<br/>CLI & Browser via gcloud"])

    subgraph GCP_Access["GCP Zero-Trust Access Layer"]
        IAP["GCP Identity-Aware Proxy (IAP)<br/>Source Range: 35.235.240.0/20<br/>IAM Auth + OS Login"]
    end

    subgraph GCP_VPC["GCP Private VPC (Tag-Based Micro-Segmentation)"]
        Edge["Existing Web Server VM<br/>Tag: monitored-edge<br/>Splunk UF + auditd + YARA"]
        Splunk["SIEM Core VM: splunk-core<br/>Rocky Linux 9 | No Public IP<br/>Splunk Enterprise + AI Toolkit"]
        MISP["CTI Core VM: misp-core<br/>Rocky Linux 9 | No Public IP<br/>MISP (Docker) + MISP42"]
        NAT["Cloud Router + Cloud NAT<br/>Outbound-Only Egress"]
    end

    ExtFeeds(["External Repos & OSINT Feeds<br/>Rocky Linux, CISA KEV, Abuse.ch"])

    %% Public Ingress to Web Tier
    Internet -->|"HTTPS / HTTP<br/>(Public Web Traffic)"| Edge

    %% Zero-Trust Admin Plane via IAP
    Admin -->|"Authenticated Tunnel"| IAP
    IAP -->|"TCP 22 (SSH)"| Edge
    IAP -->|"TCP 22 (SSH), 8000 (Web), 8088 (HEC)"| Splunk
    IAP -->|"TCP 22 (SSH), 443 (MISP UI)"| MISP

    %% East-West Micro-Segmented Data Plane
    Edge -->|"Private VPC<br/>TCP 9997 (mTLS Log Forwarding)"| Splunk
    Splunk -->|"Private VPC<br/>TCP 443 (MISP42 API & Sightings)"| MISP

    %% Outbound-Only Cloud NAT Egress
    Splunk -.->|"OS Patches & Updates"| NAT
    MISP -.->|"Threat Feed Sync"| NAT
    NAT -.->|"Stateless Outbound HTTPS<br/>(Zero Inbound Connections)"| ExtFeeds

    %% High-Contrast Styling (Light & Dark Mode Friendly)
    classDef external fill:#1e293b,stroke:#64748b,color:#f8fafc,stroke-width:1.5px;
    classDef iap fill:#7c2d12,stroke:#f97316,color:#fff7ed,stroke-width:2px;
    classDef edge fill:#1e3a5f,stroke:#38bdf8,color:#f0f9ff,stroke-width:1.5px;
    classDef core fill:#064e3b,stroke:#10b981,color:#ecfdf5,stroke-width:2px;
    classDef nat fill:#312e81,stroke:#818cf8,color:#eef2ff,stroke-width:1.5px;

    class Internet,Admin,ExtFeeds external;
    class IAP iap;
    class Edge edge;
    class Splunk,MISP core;
    class NAT nat;
```

### Security & Zero-Trust Controls

| Control Layer | Implementation | Security Objective |
| :--- | :--- | :--- |
| **Network Isolation** | `splunk-core` and `misp-core` deployed with `--no-address` (RFC1918 private IPs only) + Cloud NAT | Eliminates public attack surface on SIEM and CTI infrastructure while allowing outbound patching and feed sync. |
| **Zero-Trust Admin Access** | GCP IAP TCP forwarding (`35.235.240.0/20`) + GCP OS Login | Removes public SSH (`0.0.0.0/0:22`) and bastion VMs; ties every shell and UI tunnel to IAM identity and Cloud Audit Logs. |
| **East-West Micro-Segmentation** | Tag-based VPC firewall rules (`monitored-edge` → `splunk-core:9997`; `splunk-core` → `misp-core:443`) | Enforces least-privilege lateral paths so a compromised edge server cannot reach MISP or Splunk management ports. |
| **Host & Supply-Chain Integrity** | Shielded VMs (Secure Boot, vTPM, Integrity Monitoring), SSH-signed commits, Gitleaks pre-commit + GitHub Actions CI | Verifies boot integrity and blocks credentials, misconfigured playbooks, or broken detections before merge. |

---

## Implementation Roadmap

- [x] **Phase 0:** GitHub repo, branch protection, `secops-ci.yml`, Zero-Trust GCP VPC (IAP + Cloud NAT), and private Rocky Linux 9 VMs.
- [ ] **Phase 1:** Ansible Linux hardening (`sshd`, `firewalld`, `auditd`), Splunk Universal Forwarder over mTLS (`9997`), and `systemd`-timed YARA scanner.
- [ ] **Phase 2:** Native Splunk Enterprise (Developer License), manual CIM `props.conf`/`transforms.conf`, and Python regex HEC ingestion pipeline with `pytest`.
- [ ] **Phase 3:** Hardened MISP Docker deployment and bidirectional `MISP42` Splunk IOC enrichment & sighting pushback.
- [ ] **Phase 4:** MITRE ATT&CK-mapped Sigma rules compiled via `pySigma` in CI and validated with controlled purple-team tests.
- [ ] **Phase 5:** Splunk AI Toolkit anomaly detection (`IsolationForest` / `DensityFunction`), documented CLI break-fix drills, and clean GCP teardown.

---

## MITRE ATT&CK Detection Coverage

*Populated incrementally across Phases 1 and 4 as YARA and Sigma rules pass CI validation.*

| Detection Rule | Engine | MITRE ATT&CK ID | Telemetry Source | Status |
| :--- | :--- | :--- | :--- | :--- |
| Web Shell & Suspicious Payload Drop | YARA | `T1505.003` | Web App & `/tmp` FS Scan | Planned (Phase 1) |
| SSH Brute Force & Credential Stuffing | Sigma → SPL | `T1110` | Linux `auth.log` / `secure` | Planned (Phase 4) |
| Web Directory & SQLi Probing | Sigma → SPL | `T1190` | Web Server Access Logs | Planned (Phase 4) |
| Interactive Shell Inside Container | Sigma → SPL | `T1059.004` | `auditd` / Docker Logs | Planned (Phase 4) |
| Unauthorized `sudoers` Modification | Sigma → SPL | `T1548.003` | Linux `auditd` | Planned (Phase 4) |
| Known Malicious IOC Sighting | SPL + `MISP42` | Multiple | Web & SSH Logs vs. MISP | Planned (Phase 3) |

---

## Repository Structure

```text
gcp-zerotrust-soc-lab/
├── .github/workflows/secops-ci.yml   # Gitleaks, ansible-lint, ruff/pytest, pySigma, YARA CI
├── gcp/                              # Parameterized GCP provisioning & teardown scripts
├── ansible/                          # Idempotent hardening, Splunk UF, and YARA roles
├── splunk/                           # Custom CIM TA (props/transforms), dashboards, AI Toolkit SPL
├── detections/                       # Sigma YAML rules, YARA rules, compiled SPL, test fixtures
├── python-pipelines/                 # Regex log parser, CIM normalizer, TLS HEC shipper & tests
├── misp/                             # Hardened MISP Docker Compose configuration
└── docs/                             # Architecture diagram, redacted screenshots & break-fix log
```

---

## Troubleshooting & Break-Fix Case Studies

Real-world Linux, Docker, and Splunk diagnostic drills (permission errors, firewall drops, timestamp drift, and OOM analysis) are documented in [`docs/troubleshooting-log.md`](docs/troubleshooting-log.md).