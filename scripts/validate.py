#!/usr/bin/env python3
"""Offline structural checks for the lab's intended Kubernetes objects.

Install PyYAML in a virtual environment before use. This is not a
Kubernetes API/schema validator or a substitute for the live smoke test.
"""
from pathlib import Path
import re
import sys
import yaml

ROOT = Path(__file__).resolve().parents[1]
NS = "portfolio-kube-lab"
CORE = ROOT / "kubeproject"
EXPECTED = {
    ("Namespace", NS),
    ("PersistentVolumeClaim", "postgres-data"),
    ("Service", "postgres-service"),
    ("Deployment", "postgres"),
    ("ConfigMap", "demo-config"),
    ("Service", "demo-service"),
    ("Deployment", "demo"),
    ("ConfigMap", "nginx-config"),
    ("Service", "nginx-service"),
    ("Deployment", "nginx-proxy"),
}


def check(condition, message):
    if not condition:
        raise ValueError(message)


def validate(core=CORE):
    objects = {}
    for path in sorted(core.glob("*.yaml")):
        for doc in yaml.safe_load_all(path.read_text()):
            check(isinstance(doc, dict), f"{path.name}: non-object document")
            check("apiVersion" in doc, f"{path.name}: missing apiVersion")
            meta = doc.get("metadata", {})
            key = (doc.get("kind"), meta.get("name"))
            check(key not in objects, f"duplicate object: {key}")
            check(key[0] == "Namespace" or meta.get("namespace") == NS,
                  f"{key}: wrong namespace")
            objects[key] = doc

    check(set(objects) == EXPECTED, f"unexpected object inventory: {set(objects) ^ EXPECTED}")
    ns = objects[("Namespace", NS)]
    check(ns["metadata"]["labels"]["app.kubernetes.io/part-of"] == NS,
          "namespace ownership label missing")

    deployments = {
        name: obj for (kind, name), obj in objects.items() if kind == "Deployment"
    }
    for name, deployment in deployments.items():
        spec = deployment["spec"]
        template = spec["template"]
        labels = template["metadata"]["labels"]
        check(all(labels.get(k) == v for k, v in spec["selector"]["matchLabels"].items()),
              f"{name}: mismatched deployment selector")
        pod = template["spec"]
        check(pod.get("automountServiceAccountToken") is False,
              f"{name}: unnecessary service account token")
        for container in pod["containers"]:
            image = container["image"].rsplit("/", 1)[-1]
            check(re.search(r":\d+\.\d+(?:\.\d+)?(?:[-\w.]+)?$", image) is not None,
                  f"{name}: image tag not versioned")
            for key in ("readinessProbe", "livenessProbe"):
                check(key in container, f"{name}: missing {key}")
            for key in ("requests", "limits"):
                check({"cpu", "memory"} <= container["resources"][key].keys(),
                      f"{name}: missing resource {key}")
            for env in container.get("env", []):
                if re.search(r"PASSWORD|TOKEN|SECRET|PRIVATE_KEY", env["name"], re.I):
                    check("valueFrom" in env and "value" not in env,
                          f"{name}: literal secret environment value")

    for (kind, name), svc in objects.items():
        if kind != "Service":
            continue
        spec = svc["spec"]
        check(spec.get("type") == "ClusterIP", f"{name}: not ClusterIP")
        check(not spec.get("externalIPs"), f"{name}: exposes external IPs")
        matches = [dep for dep in deployments.values()
                   if all(dep["spec"]["template"]["metadata"]["labels"].get(k) == v
                          for k, v in spec["selector"].items())]
        check(len(matches) == 1, f"{name}: expected exactly one matching deployment")
        containers = matches[0]["spec"]["template"]["spec"]["containers"]
        port_names = {p.get("name") for c in containers for p in c.get("ports", [])}
        for port in spec["ports"]:
            check(port["targetPort"] in port_names, f"{name}: unknown targetPort")

    db = deployments["postgres"]["spec"]
    pod = db["template"]["spec"]
    check(db["strategy"]["type"] == "Recreate", "database should not use rolling update with RWO storage")
    check(any(v.get("persistentVolumeClaim", {}).get("claimName") == "postgres-data"
              for v in pod["volumes"]), "PostgreSQL PVC not attached")
    check(any(m["mountPath"] == "/var/lib/postgresql/data" and
              m["name"] == "data" for m in pod["containers"][0]["volumeMounts"]),
          "PostgreSQL data volume not mounted")
    check({"secretRef": {"name": "postgres-auth"}} in pod["containers"][0]["envFrom"],
          "database Secret reference missing")
    gateway = deployments["nginx-proxy"]["spec"]["template"]["spec"]
    check(any(v.get("secret", {}).get("secretName") == "nginx-tls"
              for v in gateway["volumes"]), "gateway TLS Secret reference missing")
    check(not list(core.glob("**/*.pem")), "PEM file exists in core")
    print(f"PASS: {len(objects)} core objects; selectors, ports, ownership, secrets, persistence, probes, resources and image versions")


if __name__ == "__main__":
    try:
        validate()
    except (ValueError, KeyError, TypeError, yaml.YAMLError) as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
