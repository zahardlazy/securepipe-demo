#!/usr/bin/env python3
"""Static regression tests for the keyless AWS workflow boundary."""

import re
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
DEPLOY = (REPO / ".github/workflows/deploy.yml").read_text(encoding="utf-8")
PLAN_PATH = REPO / ".github/workflows/aws-plan.yml"
PLAN = PLAN_PATH.read_text(encoding="utf-8") if PLAN_PATH.exists() else ""


class WorkflowTests(unittest.TestCase):
    def test_deploy_requests_oidc_without_static_aws_keys(self):
        self.assertIn("id-token: write", DEPLOY)
        self.assertIn("contents: read", DEPLOY)
        self.assertIn("configure-aws-credentials@", DEPLOY)
        self.assertIn("role-to-assume: ${{ vars.AWS_DEPLOY_ROLE_ARN }}", DEPLOY)
        self.assertNotRegex(DEPLOY, r"AKIA[0-9A-Z]{16}")
        self.assertNotIn("aws-access-key-id", DEPLOY.lower())
        self.assertNotIn("aws-secret-access-key", DEPLOY.lower())

    def test_deploy_never_prints_oidc_tokens_or_hardcodes_an_account(self):
        self.assertNotIn("Debug OIDC claims", DEPLOY)
        self.assertNotIn('echo "$TOKEN"', DEPLOY)
        self.assertNotRegex(DEPLOY, r"arn:aws:iam::\d{12}:role/")
        self.assertIn("infra/scripts/check-aws-account.sh", DEPLOY)

    def test_plan_workflow_is_manual_environment_gated_and_oidc(self):
        self.assertIn("workflow_dispatch:", PLAN)
        self.assertNotIn("push:", PLAN)
        self.assertNotIn("pull_request:", PLAN)
        self.assertIn("environment: aws-lab", PLAN)
        self.assertIn("id-token: write", PLAN)
        self.assertIn("infra/scripts/check-aws-account.sh", PLAN)
        self.assertIn("terraform plan", PLAN)
        self.assertNotIn("terraform apply", PLAN)

    def test_oidc_role_session_is_bounded(self):
        self.assertRegex(DEPLOY, r"role-session-name:\s*securepipe-deploy")
        self.assertRegex(PLAN, r"role-session-name:\s*securepipe-plan")


if __name__ == "__main__":
    unittest.main()
