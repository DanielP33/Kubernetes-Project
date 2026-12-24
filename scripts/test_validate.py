#!/usr/bin/env python3
"""Regression tests for the structural validator, using disposable file copies."""
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import shutil
import tempfile
import unittest

import yaml

from validate import CORE, validate


class ValidatorTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.core = Path(self.temp.name)
        for file in CORE.glob("*.yaml"):
            shutil.copyfile(file, self.core / file.name)

    def mutation(self, file, kind, modify):
        path = self.core / file
        docs = list(yaml.safe_load_all(path.read_text()))
        obj = next(d for d in docs if d["kind"] == kind)
        modify(obj)
        path.write_text(yaml.safe_dump_all(docs, sort_keys=False))

    def invalid(self, pattern):
        with self.assertRaisesRegex(ValueError, pattern):
            validate(self.core)

    def test_valid_baseline(self):
        with redirect_stdout(StringIO()):
            validate(self.core)

    def test_wrong_namespace(self):
        self.mutation("demo-deployment.yaml", "Deployment", lambda d: d["metadata"].update(namespace="default"))
        self.invalid("wrong namespace")

    def test_missing_workload(self):
        (self.core / "demo-deployment.yaml").unlink()
        self.invalid("unexpected object inventory")

    def test_missing_namespace_ownership(self):
        self.mutation("namespace.yaml", "Namespace",
                      lambda d: d["metadata"]["labels"].update({"app.kubernetes.io/part-of": "foreign"}))
        self.invalid("namespace ownership")

    def test_public_service(self):
        self.mutation("nginx-deployment.yaml", "Service", lambda d: d["spec"].update(type="LoadBalancer"))
        self.invalid("not ClusterIP")

    def test_external_ip(self):
        self.mutation("nginx-deployment.yaml", "Service",
                      lambda d: d["spec"].update(externalIPs=["192.0.2.1"]))
        self.invalid("exposes external IPs")

    def test_missing_target_port(self):
        self.mutation("nginx-deployment.yaml", "Service",
                      lambda d: d["spec"]["ports"][0].update(targetPort="missing"))
        self.invalid("unknown targetPort")

    def test_selector_mismatch(self):
        self.mutation("demo-deployment.yaml", "Deployment",
                      lambda d: d["spec"]["selector"]["matchLabels"].update(app="wrong"))
        self.invalid("mismatched deployment selector")

    def test_floating_image(self):
        self.mutation("demo-deployment.yaml", "Deployment",
                      lambda d: d["spec"]["template"]["spec"]["containers"][0].update(image="nginx:latest"))
        self.invalid("image tag not versioned")

    def test_missing_probe(self):
        self.mutation("demo-deployment.yaml", "Deployment",
                      lambda d: d["spec"]["template"]["spec"]["containers"][0].pop("readinessProbe"))
        self.invalid("missing readinessProbe")

    def test_literal_password(self):
        self.mutation("postgres-deployment.yaml", "Deployment",
                      lambda d: d["spec"]["template"]["spec"]["containers"][0]["env"].append(
                          {"name": "POSTGRES_PASSWORD", "value": "test-placeholder-only"}))
        self.invalid("literal secret environment value")

    def test_removed_database_volume(self):
        self.mutation("postgres-deployment.yaml", "Deployment",
                      lambda d: d["spec"]["template"]["spec"].update(volumes=[]))
        self.invalid("PostgreSQL PVC not attached")

    def test_missing_tls_reference(self):
        self.mutation("nginx-deployment.yaml", "Deployment",
                      lambda d: d["spec"]["template"]["spec"].update(volumes=[]))
        self.invalid("gateway TLS Secret reference missing")

    def test_committed_pem(self):
        (self.core / "example.pem").write_text("deliberately invalid fixture")
        self.invalid("PEM file exists in core")


if __name__ == "__main__":
    unittest.main(verbosity=2)
