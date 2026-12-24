<div align="center">
  <img src="docs/gateway-hero.svg" width="100%" alt="Kubernetes Service Gateway Lab — local infrastructure lab featuring TLS, private services and persistent storage" />
</div>

# Kubernetes Service Gateway Lab

**Build a local Kubernetes gateway with TLS, a real upstream service, and persistent PostgreSQL storage.** This portfolio lab combines practical deployment, networking, state management and safe infrastructure lifecycle operations in one isolated namespace.

[Quick start](#quick-start-local-kind-cluster) · [Architecture](#architecture) · [Validation](#validation-status) · [Original experiment](legacy/README.md)

### What this lab demonstrates

- **Secure routing** — Nginx terminates lab-generated TLS and forwards requests to a ClusterIP service.
- **Stateful infrastructure** — PostgreSQL uses a dedicated persistent volume and generated credentials, independent of the demo workload.
- **Safe operations** — dedicated local Kind context, explicit namespace ownership, probes, resource bounds, and confirmation-gated teardown.
- **Verifiable delivery** — structural checks, a live smoke command, and an isolated GitHub Actions workflow for the documented setup.

> **Scope:** local, disposable lab; not a production or internet-facing deployment. The original 2024 cloud exercise included Plik, Wiki.js, OneTimeSecret and EJBCA. Their historical manifests are retained for review, not presented as tested or automatically deployed.

## Architecture

<div align="center">
  <img src="docs/runtime-topology.svg" width="100%" alt="Runtime topology: local client port-forwards TLS to Nginx, which proxies to a demo ClusterIP service. PostgreSQL independently uses an authentication Secret and a one GiB persistent volume claim, all inside the isolated portfolio-kube-lab namespace." />
</div>

The gateway terminates TLS and proxies to a deliberately small demo service. PostgreSQL demonstrates persistent storage and generated secret injection independently of the HTTP demo. The [historical exercise](legacy/README.md) records the intended application integrations, without pretending that the old images, dependencies and authentication flows are ready for a modern cluster.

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

## Validation status

> **Verified in a real disposable Kind cluster (24 December 2026).** [Passing extended regression CI](https://github.com/DanielP33/Kubernetes-Project/actions/runs/51603230351) for runtime revision `dc10373`: all 14 structural regression tests and the live deployment, wrong-context/namespace/confirmation guards, idempotent redeploy, ClusterIP isolation, trusted and wrong-host TLS checks, PostgreSQL persistence, repeated smoke and namespace-scoped teardown passed. The unrelated default namespace sentinel survived, and Kind cleanup succeeded. This is lab-level verification, not a production guarantee.

- Static checks: install PyYAML in a virtual environment and run `python3 scripts/validate.py`; no cluster or cloud account required. The check validates YAML, expected core objects, namespace ownership, labels/selectors, explicit image tags, probes, resource requests/limits, storage attachment and absence of public Services or literal password fields in core manifests.
- The deployment script is also syntax-checked with `bash -n kubeproject/run.sh`.
- Nginx and PostgreSQL image tags were checked against the Docker Official Images [nginx](https://github.com/docker-library/official-images/blob/master/library/nginx) and [postgres](https://github.com/docker-library/official-images/blob/master/library/postgres) manifests when this revision was prepared. Version tags are not immutable digests; review them periodically.
- [Isolated CI smoke workflow](.github/workflows/kind-smoke.yml) runs the actual `deploy`, `status`, and `smoke` entry points on a standard public GitHub-hosted Ubuntu runner. The [Actions runs](https://github.com/DanielP33/Kubernetes-Project/actions/workflows/kind-smoke.yml) are the source of truth for the result on each commit. It also runs CI-only regression checks for invalid CLI/context targets, unowned namespace refusal, idempotent redeploy preserving Secrets/PVC/data, ClusterIP-only services, negative TLS hostname verification, PostgreSQL persistence across a pod restart, and confirmed teardown retaining unrelated namespace data. The workflow always attempts cluster cleanup. The four historical templates were checked as valid reference YAML with review-only image tags and ClusterIP Services, but intentionally remain outside the core and were not deployed. Do not equate passing lab tests with production readiness.

## Repository layout

- `kubeproject/` — core manifests and context-scoped lifecycle script
- `scripts/validate.py` and `scripts/test_validate.py` — offline static checks and 14 structural regression tests
- `scripts/regression.sh` — CI-only destructive-fixture/negative regression checks, for the disposable runner only
- `legacy/` — historical architecture and non-deployable application templates

The original lab remains available through Git history. Do not commit credentials or certificates into the repository. Any credential previously used outside a disposable lab should be rotated rather than relying on removal from the current revision.
