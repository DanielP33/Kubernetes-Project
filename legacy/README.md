# Historical application exercise (2024)

The original project configured Nginx on a Kubernetes cluster as an HTTPS reverse proxy for four internal applications. A separate PostgreSQL deployment was intended as a database dependency; the original manifests did not fully wire the apps to their required databases, cache systems or persistence. It used the default namespace, floating tags and AWS LoadBalancer/DDNS. Those are historical assumptions, not instructions for a new deployment.

| Original service | Container/service ports | Work needed before deployment |
| --- | --- | --- |
| Plik | 8080 | Verify a supported image; configure files/storage and application settings. |
| Wiki.js | 3000 | Verify a supported image; configure database connection, secrets and persistent data. |
| OneTimeSecret | 7143 | Verify maintained image and supported port; configure its datastore and secret material. |
| EJBCA | 8080 / 8443 | Verify supported CE image and prerequisites; initialize CA, identity and authentication; validate upstream TLS independently. |

The files in `templates/` retain the original shape (Deployments and ClusterIP Services) and image repository names for reference, but are **not deployable manifests**: they have deliberately invalid/unresolved image tags, a `.yaml.txt` extension, and no instructions to expose them publicly. Original versions are still in Git history.

The current restored deployments are in [kubeproject/apps](../kubeproject/apps/). For any future changes, first validate the application's official image, exact version, dependency and licensing requirements and internal service ports. Add namespace-scoped Secrets, storage, resource limits/probes and authentication as appropriate; then test that application independently and its gateway path. Do not reuse the original public hostnames or create public load balancers until that work has been done and authorized.
