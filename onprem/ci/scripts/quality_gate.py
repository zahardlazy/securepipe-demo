#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Security Quality Gate — SecurePipe Sprint 2, Week 3 (Mlo Tay).

Task (Fri 16/10): "Integrate Security Quality Gate logic (Critical -> fail)".
Task (Thu 15/10): "Tune Quality Gate severity thresholds".

Exit code:
  0 = PASS  — no finding above the blocking threshold
  1 = FAIL  — a Critical finding (Trivy), or a SAST ERROR finding that is not
              accepted in docs/accepted-findings.json

Thresholds (details and reasons: docs/quality-gate.md).

Usage:
  python3 quality_gate.py \
      --trivy   trivy-results.json \
      --semgrep semgrep-results.json \
      --baseline docs/accepted-findings.json

Notes:
  - Trivy runs with --trivyignore .trivyignore before it writes the JSON, so
    CVEs that were accepted do NOT appear here.
  - Semgrep does NOT hide findings by source path (repository rule: findings
    stay visible). A Semgrep ERROR finding may only pass if its fingerprint is
    in the baseline, with a reason.
"""

import argparse
import json
import sys
from datetime import date

# ---------------------------------------------------------------------------
# QUALITY THRESHOLDS — must match docs/quality-gate.md
# ---------------------------------------------------------------------------
TRIVY_FAIL = {"CRITICAL"}          # blocks the build
TRIVY_WARN = {"HIGH"}              # warning, does not block
SEMGREP_FAIL = {"ERROR"}           # blocks the build unless in the baseline
SEMGREP_WARN = set()               # WARNING/INFO: reported only

HEADER = r"""
============================================================
  SECURITY QUALITY GATE  (Sprint 2 W3 — Critical = fail)
============================================================
"""


def load_json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except FileNotFoundError:
        print(f"::error::Cannot read {path} — the gate cannot decide (fail-closed).")
        sys.exit(1)
    except json.JSONDecodeError as exc:
        print(f"::error::{path} is not valid JSON: {exc}")
        sys.exit(1)


def parse_trivy(data):
    """Trivy JSON: Results[].Vulnerabilities[]"""
    findings = []
    for result in data.get("Results") or []:
        for vuln in result.get("Vulnerabilities") or []:
            findings.append({
                "id": vuln.get("VulnerabilityID", "?"),
                "pkg": "{}:{}".format(vuln.get("PkgName", "?"), vuln.get("InstalledVersion", "?")),
                "severity": (vuln.get("Severity") or "UNKNOWN").upper(),
            })
    return findings


def parse_semgrep(data):
    """Semgrep JSON: results[].extra.severity"""
    findings = []
    for res in data.get("results") or []:
        extra = res.get("extra") or {}
        findings.append({
            "rule": res.get("check_id", "?"),
            "path": (res.get("path") or "").replace("\\", "/"),
            "line": (res.get("start") or {}).get("line", 0),
            "severity": (extra.get("severity") or "INFO").upper(),
        })
    return findings


def fingerprint(finding):
    """Fingerprint format: <path>:<rule>:<line> — the same idea as .gitleaksignore."""
    return "{}:{}:{}".format(finding["path"], finding["rule"], finding["line"])


def load_baseline(path):
    data = load_json(path)
    entries = data.get("semgrep_error_findings", [])
    return {e["fingerprint"]: e for e in entries}


def review_overdue(entry):
    """Report baseline entries past their review date (does not block the build)."""
    try:
        return date.today() > date.fromisoformat(entry.get("review_by", "9999-12-31"))
    except ValueError:
        return False


def main():
    ap = argparse.ArgumentParser(description="Security Quality Gate")
    ap.add_argument("--trivy", required=True, help="trivy-results.json")
    ap.add_argument("--semgrep", required=True, help="semgrep-results.json")
    ap.add_argument("--baseline", required=True, help="docs/accepted-findings.json")
    args = ap.parse_args()

    print(HEADER)
    print("Thresholds: Trivy {} = BLOCK | Trivy {} = warning".format(
        "/".join(sorted(TRIVY_FAIL)), "/".join(sorted(TRIVY_WARN)) or "-"))
    print("            Semgrep {} = BLOCK unless in the baseline | WARNING/INFO = report\n".format(
        "/".join(sorted(SEMGREP_FAIL))))

    violations = []

    # ------------------------------------------------------------------
    # 1. Trivy (SCA) — Critical -> fail
    # ------------------------------------------------------------------
    trivy = parse_trivy(load_json(args.trivy))
    trivy_fail = [f for f in trivy if f["severity"] in TRIVY_FAIL]
    trivy_warn = [f for f in trivy if f["severity"] in TRIVY_WARN]

    print("[1] Trivy SCA — {} findings (after .trivyignore)".format(len(trivy)))
    for sev in ("CRITICAL", "HIGH", "MEDIUM", "LOW", "UNKNOWN"):
        count = sum(1 for f in trivy if f["severity"] == sev)
        if count:
            print("    {:<9} : {}".format(sev, count))
    for f in trivy_fail:
        print("::error::TRIVY BLOCK — {} ({}) {}".format(f["id"], f["pkg"], f["severity"]))
        violations.append("Trivy {} ({})".format(f["id"], f["pkg"]))
    for f in trivy_warn:
        print("::warning::Trivy HIGH — {} ({}): not blocking, fix before the Sprint review".format(
            f["id"], f["pkg"]))

    # ------------------------------------------------------------------
    # 2. Semgrep (SAST) — ERROR outside the baseline -> fail
    # ------------------------------------------------------------------
    semgrep_data = load_json(args.semgrep)
    semgrep_errors = semgrep_data.get("errors") or []
    if semgrep_errors:
        print("::error::SEMGREP BLOCK — the scanner reported {} parse errors; gate fails closed".format(len(semgrep_errors)))
        violations.append("Semgrep parse errors ({})".format(len(semgrep_errors)))
    semgrep = parse_semgrep(semgrep_data)
    baseline = load_baseline(args.baseline)
    semgrep_fail = [f for f in semgrep if f["severity"] in SEMGREP_FAIL]
    semgrep_warn = [f for f in semgrep if f["severity"] not in SEMGREP_FAIL and f["severity"] in {"WARNING"}]

    accepted, blocking = [], []
    for f in semgrep_fail:
        fp = fingerprint(f)
        if fp in baseline:
            accepted.append((fp, baseline[fp]))
        else:
            blocking.append(f)

    print("\n[2] Semgrep SAST — {} ERROR / {} WARNING findings".format(
        len(semgrep_fail), len(semgrep_warn)))
    print("    Accepted in the baseline: {} (still shown in the scan — findings stay visible)".format(len(accepted)))
    for fp, entry in accepted:
        note = " — REVIEW OVERDUE (due {})".format(entry["review_by"]) if review_overdue(entry) else ""
        print("    [accepted] {}{}".format(fp, note))
        if note:
            print("::warning::Baseline entry past its review date: {}".format(fp))
    for f in blocking:
        print("::error::SEMGREP BLOCK — {} (line {})".format(fingerprint(f), f["line"]))
        violations.append("Semgrep {} ({}:{})".format(f["rule"], f["path"], f["line"]))

    # ------------------------------------------------------------------
    # 3. Decision
    # ------------------------------------------------------------------
    print("\n" + "=" * 60)
    if violations:
        print("QUALITY GATE: FAIL — {} violations".format(len(violations)))
        for v in violations:
            print("  - {}".format(v))
        print("Fix: change the code, or triage into docs/accepted-findings.json / .trivyignore with a reason.")
        sys.exit(1)
    print("QUALITY GATE: PASS — no unexplained Critical finding.")
    sys.exit(0)


if __name__ == "__main__":
    main()
