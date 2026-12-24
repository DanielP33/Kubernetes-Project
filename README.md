# Kubernetes Service Gateway Lab

A portfolio lab for running a small set of services behind a TLS-enabled Nginx reverse proxy on Kubernetes. The original 2024 exercise deployed a gateway, PostgreSQL, Plik, Wiki.js, OneTimeSecret and EJBCA on a cloud cluster. This revised edition separates the demonstrable core from the historical application experiments.

> **Scope:** local, disposable lab; not a production or internet-facing deployment. The core is designed for Kind and has static manifest checks. A live cluster smoke test is provided; see [validation status](#validation-status). The legacy services are not presented as tested or automatically deployed.

## Architecture

```mermaid
flowchart LR
    Client["Local client"] -->|"kubectl port-forward / TLS"| Gateway["Nginx gateway"]
    subgraph Lab["Namespace: portfolio-kube-lab"]
        Gateway -->|"HTTP / ClusterIP"| Demo["Demo HTTP service"]
        TLS["TLS Secret"] --> Gateway
        PG["PostgreSQL"] --- PVC["1 GiB PVC"]
        DB["Generated DB Secret"] --> PG
    end
    Legacy["Historical service templates"] -. "Future integration" .-> Gateway
```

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

Deployment generates a unique PostgreSQL password and short-lived self-signed certificate on first use; subsequent runs reuse the Secrets. The script does not use or change your default kubectl context. It waits for the deployments and refuses to adopt an existing unlabelled namespace.

The smoke command port-forwards TLS on 127.0.0.1:18443, uses the lab certificate as its CA, verifies the gateway returns the exact demo response, and executes a simple SQL query inside PostgreSQL. If port 18443 is occupied, stop the other listener or adjust the script; the smoke command refuses to proceed unless its own forward starts.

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

- Static checks: install PyYAML in a virtual environment and run `python3 scripts/validate.py`; no cluster or cloud account required. The check validates YAML, expected core objects, namespace ownership, labels/selectors, explicit image tags, probes, resource requests/limits, storage attachment and absence of public Services or literal password fields in core manifests.
- The deployment script is also syntax-checked with `bash -n kubeproject/run.sh`.
- Nginx and PostgreSQL image tags were checked against the Docker Official Images [nginx](https://github.com/docker-library/official-images/blob/master/library/nginx) and [postgres](https://github.com/docker-library/official-images/blob/master/library/postgres) manifests when this revision was prepared. Version tags are not immutable digests; review them periodically.
- **No live cluster deployment has been run for this revision.** The smoke command is the intended live validation entry point. The historical templates are intentionally outside the core and not exercised. Do not equate static checks with production readiness.

## Repository layout

- `kubeproject/` — core manifests and context-scoped lifecycle script
- `scripts/validate.py` — offline static checks for the core
- `legacy/` — historical architecture and non-deployable application templates

The original lab remains available through Git history. Do not commit credentials or certificates into the repository. Any credential previously used outside a disposable lab should be rotated rather than relying on removal from the current revision.
