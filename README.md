<div align="center">
  <img src="docs/gateway-hero.svg" width="100%" alt="Kubernetes Multi-Service Infrastructure Lab — Plik, Wiki.js, OneTimeSecret, EJBCA, TLS and persistent storage" />
</div>

# Kubernetes Multi-Service Infrastructure Lab

**A complete multi-service Kubernetes infrastructure lab, from private networking and TLS routing to file sharing, documentation, one-time secrets and certificate management.**

Originally built around an AWS-hosted Nginx gateway, the project now brings the original four applications into a reproducible local cluster and preserves the smaller gateway and independent PostgreSQL lab for infrastructure exercises.

[Quick start](#quick-start) · [Architecture](#architecture) · [AWS architecture](docs/aws-architecture.md)

## Architecture

<div align="center">
  <img src="docs/app-topology.svg" width="100%" alt="Nginx routes local TLS to Plik, Wiki.js and OneTimeSecret; EJBCA has its own client-certificate TLS endpoint. Dedicated PostgreSQL databases, Valkey and persistent volumes support the four services. The original smaller demo is also available." />
</div>

| Service | Role | Data |
| --- | --- | --- |
| [**Plik**](https://github.com/root-gg/plik) | Temporary file sharing | Persistent files and SQLite metadata |
| [**Wiki.js**](https://js.wiki/) | Collaborative documentation | Dedicated PostgreSQL |
| [**OneTimeSecret**](https://onetimesecret.com/) | Single-use secret links | Authenticated Valkey with persistent storage |
| [**EJBCA CE**](https://www.ejbca.org/) | Certificate authority and PKI administration | Dedicated PostgreSQL and persistent local state |
| **Nginx** | TLS termination, hostname-based routing and dashboard | Generated lab TLS Secret |

The application gateway serves three HTTP apps by hostname; EJBCA retains its native client-certificate HTTPS interface on a separate local port so administrator authentication is not stripped by TLS termination. All Services are ClusterIP; the browser connects through loopback port forwards, never public cloud resources.

## Quick start

Requirements: Docker, Kind, kubectl, Bash, OpenSSL 1.1.1+, curl and Python 3 for smoke checks. Allocate about **8 GiB RAM / 4 CPU cores and 15 GiB free disk** for the full lab, including container images and the Java-based EJBCA service. It is a disposable local environment.

```bash
kind create cluster --name portfolio-kube-lab
bash kubeproject/run.sh deploy-apps --context kind-portfolio-kube-lab
bash kubeproject/run.sh status --context kind-portfolio-kube-lab
```

The first deployment creates dedicated database passwords, Valkey authentication, OneTimeSecret encryption material, EJBCA encryption material and TLS certificates in Kubernetes Secrets. Existing secrets are reused. The app deployment refuses to recreate missing credentials when corresponding persistent data already exists.

Start these two forwards in separate terminals:

```bash
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab port-forward --address 127.0.0.1 svc/apps-gateway-service 18443:443
```

```bash
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab port-forward --address 127.0.0.1 svc/ejbca-service 19443:8443
```

Open the dashboard at **https://localhost:18443/**.

| Application | Local URL |
| --- | --- |
| Plik | https://plik.localhost:18443/ |
| Wiki.js | https://wiki.localhost:18443/ |
| OneTimeSecret | https://secret.localhost:18443/ |
| EJBCA | https://localhost:19443/ejbca/adminweb/ |

The three `.localhost` names resolve to loopback in supported browsers. If required, map them locally to `127.0.0.1`; do not change public DNS. The fixed local gateway port is included in generated file/secret links. The lab uses a self-signed gateway certificate; export the public leaf to verify HTTPS with curl, rather than disabling verification:

```bash
cert=$(mktemp)
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab get secret apps-tls -o jsonpath='{.data.tls\.crt}' | openssl base64 -d -A > "$cert"
curl --cacert "$cert" --resolve plik.localhost:18443:127.0.0.1 https://plik.localhost:18443/health
rm -f "$cert"
```

Complete Wiki.js's setup wizard with a lab-only administrator. OneTimeSecret is configured in simple mode, with no external mail or open account registration. Plik accepts temporary uploads inside this local lab only. For EJBCA, follow the [vendor's client-certificate enrollment guide](https://docs.keyfactor.com/ejbca/9.6.2/quick-start-guide-start-ejbca-container-with-clien); the initial administrator enrollment details are available to the operator in the EJBCA pod logs. Keep those credentials private and do not install lab CA certificates as system-wide trust anchors.

## Lightweight infrastructure exercise

For a faster exercise, the original modernized demo remains available independently:

```bash
bash kubeproject/run.sh deploy --context kind-portfolio-kube-lab
bash kubeproject/run.sh smoke --context kind-portfolio-kube-lab
```

It creates a separate TLS Nginx gateway backed by a deterministic HTTP demo, and an independent PostgreSQL dataset. [Core topology](docs/runtime-topology.svg) shows the original simplified deployment.

## Operations

```bash
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab get pods,svc,pvc
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab logs deployment/wiki
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab describe pvc/plik-data
```

Dependencies have their own storage and credentials. Do not regenerate application encryption keys or database passwords without a coordinated rotation; retain the original Secrets with backups. These are single-replica local services, not high-availability production systems.

To remove the dedicated namespace including its databases and uploads:

```bash
bash kubeproject/run.sh teardown --context kind-portfolio-kube-lab --confirm-delete
kind delete cluster --name portfolio-kube-lab
```

The namespace label and loopback Kind API endpoint are checked before changes. Teardown destroys its PVCs and data.

## Repository layout

- `kubeproject/` — core Nginx and PostgreSQL exercise and guarded CLI
- `kubeproject/apps/` — four applications, dependencies, storage and full gateway
- `docs/` — diagrams and original AWS architecture notes
- `legacy/` — historical manifests from the initial exercise, retained for context
