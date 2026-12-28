#!/usr/bin/env python3
"""Check manifest inventory and deployment wiring without a cluster."""
from pathlib import Path
import re
import sys
import yaml

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "kubeproject" / "apps"
NS = "portfolio-kube-lab"
NAMES = {"plik", "wiki", "wiki-db", "secret", "valkey", "ejbca", "ejbca-db", "apps-gateway"}
SECRETS = {
    "wiki-db-auth": {"password"}, "ejbca-db-auth": {"password"},
    "ots-auth": {"secret", "valkey-url", "valkey-password"},
    "ejbca-keys": {"encryption-key"}, "apps-tls": {"tls.crt", "tls.key"},
}
PVCS = {"plik-data", "wiki-db-data", "ejbca-db-data", "valkey-data", "ejbca-state"}

def validate(folder=APP):
    objects = {}
    for path in sorted(folder.glob("*.yaml")):
        for obj in yaml.safe_load_all(path.read_text()):
            key = obj["kind"], obj["metadata"]["name"]
            assert key not in objects, key
            assert obj["metadata"]["namespace"] == NS, key
            objects[key] = obj
    deps = {n: d for (k, n), d in objects.items() if k == "Deployment"}
    assert set(deps) == NAMES
    assert {n for k, n in objects if k == "Service"} == {f"{n}-service" for n in NAMES}
    assert {n for k, n in objects if k == "PersistentVolumeClaim"} == PVCS
    for name, dep in deps.items():
        spec = dep["spec"]
        pod = spec["template"]["spec"]
        assert pod["automountServiceAccountToken"] is False
        assert pod["securityContext"]["seccompProfile"]["type"] == "RuntimeDefault"
        labels = spec["template"]["metadata"]["labels"]
        assert all(labels[k] == v for k, v in spec["selector"]["matchLabels"].items())
        svc = objects["Service", name + "-service"]["spec"]
        assert svc["type"] == "ClusterIP" and not svc.get("externalIPs")
        assert all(labels[k] == v for k, v in svc["selector"].items())
        c = pod["containers"][0]
        assert re.search(r":v?\d+\.\d+(?:\.\d+)?(?:[-\w.]+)?(?:@sha256:[0-9a-f]{64})?$", c["image"]), name
        assert c["securityContext"]["allowPrivilegeEscalation"] is False
        assert set(("startupProbe","readinessProbe","livenessProbe")) <= c.keys()
        assert all({"cpu","memory"} <= c["resources"][k].keys() for k in ("requests","limits"))
        assert all(t["targetPort"] in {port["name"] for port in c["ports"]} for t in svc["ports"])
        for env in c.get("env", []):
            if "valueFrom" in env:
                ref = env["valueFrom"]["secretKeyRef"]
                assert ref["key"] in SECRETS[ref["name"]], (name, env)
            elif re.search("PASSWORD|ENCRYPTION_KEY|VALKEY_URL|^SECRET$", env["name"]):
                raise AssertionError(f"Literal credential: {name}/{env['name']}")
        for vol in pod.get("volumes",[]):
            if "persistentVolumeClaim" in vol:
                assert vol["persistentVolumeClaim"]["claimName"] in PVCS
                assert spec["strategy"]["type"] == "Recreate"
                assert vol["name"] in {m["name"] for m in c.get("volumeMounts",[])}
            elif "secret" in vol:
                assert vol["secret"]["secretName"] in SECRETS
            elif "configMap" in vol:
                assert ("ConfigMap",vol["configMap"]["name"]) in objects
    assert set(objects["Service","ejbca-service"]["spec"]["ports"][0].values()) == {"https",8443}
    assert len(objects["Service","ejbca-service"]["spec"]["ports"]) == 1
    assert {"TLS_SETUP_ENABLED":"true","DATABASE_JDBC_URL":"jdbc:postgresql://ejbca-db-service:5432/ejbca"}.items() <= {e["name"]:e.get("value") for e in deps["ejbca"]["spec"]["template"]["spec"]["containers"][0]["env"]}.items()
    cfg=objects["ConfigMap","apps-nginx"]["data"]["default.conf"]
    for host,svc in [("plik.localhost","plik-service:8080"),("wiki.localhost","wiki-service:3000"),("secret.localhost","secret-service:3000")]:
        assert f"server_name {host};" in cfg and f"proxy_pass http://{svc};" in cfg
    assert "proxy_pass https://ejbca" not in cfg
    assert not list(folder.rglob("*.pem"))
    print(f"PASS: {len(objects)} application objects with dedicated storage, versioned images, secrets, probes and private routes")

if __name__ == "__main__":
    try: validate()
    except (AssertionError, KeyError, TypeError, yaml.YAMLError) as exc:
        print(f"FAIL: {exc}",file=sys.stderr);sys.exit(1)
