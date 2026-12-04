#!/usr/bin/env python3
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

GATE = Path(__file__).resolve().parents[1] / "ci" / "scripts" / "quality_gate.py"


class QualityGateRegressionTests(unittest.TestCase):
    def test_semgrep_parse_errors_fail_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "trivy.json").write_text(json.dumps({"Results": []}), encoding="utf-8")
            (root / "semgrep.json").write_text(
                json.dumps({"results": [], "errors": [{"message": "parse error"}]}),
                encoding="utf-8",
            )
            (root / "baseline.json").write_text(
                json.dumps({"semgrep_error_findings": []}), encoding="utf-8"
            )
            proc = subprocess.run(
                [sys.executable, str(GATE), "--trivy", str(root / "trivy.json"),
                 "--semgrep", str(root / "semgrep.json"), "--baseline", str(root / "baseline.json")],
                text=True, capture_output=True, check=False,
            )
        self.assertNotEqual(proc.returncode, 0, "scanner parse errors must block the gate")
        self.assertIn("SEMGREP", proc.stdout.upper())


if __name__ == "__main__":
    unittest.main()
