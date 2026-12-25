<div align="center">
  <img src="docs/gateway-hero.svg" width="100%" alt="Kubernetes Service Gateway Lab — local infrastructure lab featuring TLS, private services and persistent storage" />
</div>

# Kubernetes Service Gateway Lab

**Build a local Kubernetes gateway with TLS, a real upstream service, and persistent PostgreSQL storage.** This portfolio lab combines practical deployment, networking, state management and safe infrastructure lifecycle operations in one isolated namespace.

[Quick start](#quick-start-local-kind-cluster) · [Architecture](#architecture) · [Original experiment](legacy/README.md)

### What this lab demonstrates

- **Secure routing** — Nginx terminates lab-generated TLS and forwards requests to a ClusterIP service.
- **Stateful infrastructure** — PostgreSQL uses a dedicated persistent volume and generated credentials, independent of the demo workload.
- **Safe operations** — dedicated local Kind context, explicit namespace ownership, probes, resource bounds, and confirmation-gated teardown.

> **Scope:** local, disposable lab; not a production or internet-facing deployment. The original 2024 cloud exercise included Plik, Wiki.js, OneTimeSecret and EJBCA. Their historical manifests are reference material; the current quick start deploys the gateway, demo service and PostgreSQL.

## Architecture

<div align="center">
  <img src="docs/runtime-topology.svg" width="100%" alt="Runtime topology: local client port-forwards TLS to Nginx, which proxies to a demo ClusterIP service. PostgreSQL independently uses an authentication Secret and a one GiB persistent volume claim, all inside the isolated portfolio-kube-lab namespace." />
</div>

The gateway terminates TLS and proxies to a deliberately small demo service. PostgreSQL demonstrates persistent storage and generated secret injection independently of the HTTP demo. The [2024 exercise](legacy/README.md) documents the original application integrations; the current local gateway is the reproducible deployment.

| Component | Purpose |
| --- | --- |
| Nginx gateway | TLS termination, private reverse proxy, health and readiness endpoints |
| Demo HTTP service | Predictable upstream to verify the gateway path |
| PostgreSQL | Cluster-internal database with persistent storage |
| Kubernetes Secrets | Generated lab-only credentials and TLS material |
| Dedicated namespace | Isolates resources and scopes setup/cleanup |

## Quick start (local Kind cluster)

Requirements: Docker, Kind, kubectl (compatible with the cluster version), Bash, OpenSSL 1.1.1+ and curl. A default StorageClass providing dynamically provisioned local storage must exist. Use only a disposable local cluster.

```bash
kind create cluster --name portfolio-kube-lab
kubectl --context kind-portfolio-kube-lab get storageclass
bash kubeproject/run.sh deploy --context kind-portfolio-kube-lab
bash kubeproject/run.sh status --context kind-portfolio-kube-lab
bash kubeproject/run.sh smoke --context kind-portfolio-kube-lab
```

Deployment generates a unique PostgreSQL password and short-lived self-signed certificate on first use; subsequent runs reuse the Secrets. The script does not use or change your default kubectl context. It checks the selected context's loopback API endpoint matches the named local Kind cluster before contacting Kubernetes; it waits for the deployments and refuses to adopt an existing unlabelled namespace.

The smoke command port-forwards TLS on a fresh loopback port allocated by kubectl, uses the lab certificate as its CA, verifies the exact gateway response, and executes a simple SQL query in PostgreSQL. It verifies its own forward starts and reaps it on exit; running the smoke command twice should not leave a listener behind.

### Inspect the gateway manually

In one terminal:

```bash
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab port-forward --address 127.0.0.1 svc/nginx-service 18443:443
```

In another, obtain only the public leaf certificate and use it as the trusted certificate for the request:

```bash
cert=$(mktemp)
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab get secret nginx-tls -o jsonpath='{.data.tls\.crt}' | openssl base64 -d -A > "$cert"
curl --cacert "$cert" https://localhost:18443/
rm -f "$cert"
```

Expected response: `portfolio gateway demo`. The self-signed certificate is not trusted by public browsers, and should not be installed as a system-wide trust anchor. No public DNS, LoadBalancer or cloud resources are needed.

## Operations

```bash
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab get pods,svc,pvc
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab logs deployment/nginx-proxy
kubectl --context kind-portfolio-kube-lab -n portfolio-kube-lab describe pvc/postgres-data
```

The database PVC should remain Bound across pod restarts; this lab does not implement database backups, HA, monitoring or disaster recovery. Rotate/recreate the Secrets deliberately rather than editing the password of an initialized database without updating PostgreSQL itself. If a certificate expires, recreate the isolated lab or rotate the TLS Secret and restart the gateway.

### Teardown (destructive to this lab only)

```bash
bash kubeproject/run.sh teardown --context kind-portfolio-kube-lab --confirm-delete
```

This explicitly deletes only the labelled `portfolio-kube-lab` namespace in the selected Kind context **including its database PVC and data**; the backing volume may also be deleted. To remove the entire disposable Kind cluster you created, separately run `kind delete cluster --name portfolio-kube-lab`.

## Repository layout

- `kubeproject/` — core manifests and context-scoped lifecycle script
- `legacy/` — historical architecture and non-deployable application templates

The original lab remains available in Git history. Keep credentials and private keys outside version control; rotate any previously committed credential that was used beyond the lab.
