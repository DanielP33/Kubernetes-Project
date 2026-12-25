# Developer validation

Run local commands from the repository root.

## Validation status

> **Verified in a real disposable Kind cluster (24 December 2026).** [Passing extended regression CI](https://github.com/DanielP33/Kubernetes-Project/actions/runs/51603230351) for runtime revision `dc10373`: all 14 structural regression tests and the live deployment, wrong-context/namespace/confirmation guards, idempotent redeploy, ClusterIP isolation, trusted and wrong-host TLS checks, PostgreSQL persistence, repeated smoke and namespace-scoped teardown passed. The unrelated default namespace sentinel survived, and Kind cleanup succeeded. The verified scope is the local Kind lab.

- Static checks: install PyYAML in a virtual environment and run `python3 scripts/validate.py`; no cluster or cloud account required. The check validates YAML, expected core objects, namespace ownership, labels/selectors, explicit image tags, probes, resource requests/limits, storage attachment and absence of public Services or literal password fields in core manifests.
- The deployment script is also syntax-checked with `bash -n kubeproject/run.sh`.
- Nginx and PostgreSQL image tags were checked against the Docker Official Images [nginx](https://github.com/docker-library/official-images/blob/master/library/nginx) and [postgres](https://github.com/docker-library/official-images/blob/master/library/postgres) manifests when this revision was prepared. Version tags are not immutable digests; review them periodically.
- [Isolated CI smoke workflow](../.github/workflows/kind-smoke.yml) runs the actual `deploy`, `status`, and `smoke` entry points on a standard public GitHub-hosted Ubuntu runner. The [Actions runs](https://github.com/DanielP33/Kubernetes-Project/actions/workflows/kind-smoke.yml) are the source of truth for the result on each commit. It also runs CI-only regression checks for invalid CLI/context targets, unowned namespace refusal, idempotent redeploy preserving Secrets/PVC/data, ClusterIP-only services, negative TLS hostname verification, PostgreSQL persistence across a pod restart, and confirmed teardown retaining unrelated namespace data. The workflow always attempts cluster cleanup. The four historical application templates are validated as reference YAML; their deployment and production readiness are outside the current test scope.
