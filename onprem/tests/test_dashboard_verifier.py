#!/usr/bin/env python3
import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

MODULE = Path(__file__).resolve().parents[1] / "dashboard" / "verify" / "verify_live.py"


def load_module():
    spec = importlib.util.spec_from_file_location("verify_live", MODULE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class DashboardVerifierTests(unittest.TestCase):
    def test_dashboard_url_comes_from_configured_port(self):
        module = load_module()
        with tempfile.TemporaryDirectory() as tmp:
            env = Path(tmp) / ".env"
            env.write_text("PORT=18092\n", encoding="utf-8")
            self.assertEqual(module.dashboard_url(env), "http://127.0.0.1:18092")
            env.write_text("PORT=18123\n", encoding="utf-8")
            self.assertEqual(module.dashboard_url(env), "http://127.0.0.1:18123")

    def test_main_uses_local_token_for_job_requests(self):
        module = load_module()
        pipeline = {"id": 1, "status": "success"}
        jobs = []
        snapshot = {
            "pipeline": {"id": 1, "status": "success"},
            "swimlane": [],
            "nodes": [{"id": name, "state": "success", "badge": "ok", "digest": "sha256:test"}
                      for name in ("app", "harbor", "kaniko-build")],
            "edges": [],
            "overall": {"state": "healthy"},
        }

        def fake_req(method, url, token=None, body=None, ctx=None):
            if url.endswith("/pipelines/1"):
                return 200, pipeline
            if "/pipelines/1/jobs" in url:
                return 200, jobs
            if url.endswith("/api/state"):
                return 200, snapshot
            raise AssertionError(url)

        with patch.object(module, "start", return_value=(1, None)), \
             patch.object(module, "req", side_effect=fake_req), \
             patch.object(module.time, "sleep"), \
             patch.object(module.sys, "argv", ["verify_live.py", "main"]), \
             patch.object(module.Path, "read_text", return_value="test-token\n"):
            module.main()


if __name__ == "__main__":
    unittest.main()
