#!/usr/bin/env python3
"""Assert the safety and scope properties of a Terraform plan JSON."""

import argparse
import json
import re
import sys
import unittest
from pathlib import Path

PLAN = {}
EXPECTED = {}


def managed_resources():
    resources = []
    for change in PLAN.get("resource_changes", []):
        if change.get("mode") == "managed":
            resources.append(change)
    return resources


def resources_of_type(resource_type):
    return [
        change
        for change in managed_resources()
        if change.get("type") == resource_type
    ]


def only_resource(resource_type):
    resources = resources_of_type(resource_type)
    if len(resources) != 1:
        raise AssertionError(
            f"expected exactly one {resource_type}, found {len(resources)}"
        )
    return resources[0]


class TerraformPlanTests(unittest.TestCase):
    def test_plan_is_create_only_for_the_lab(self):
        changes = managed_resources()
        self.assertGreater(len(changes), 20, "lab stack is unexpectedly small")
        for change in changes:
            actions = set(change["change"]["actions"])
            self.assertFalse(
                {"delete", "replace"} & actions,
                f"destructive action for {change['address']}: {actions}",
            )
            self.assertTrue(
                actions <= {"create", "update", "no-op"},
                f"unexpected action for {change['address']}: {actions}",
            )

    def test_plan_targets_only_the_emulated_account(self):
        variables = PLAN.get("variables", {})
        self.assertIn("local_mode", variables)
        self.assertIn("aws_account_id", variables)
        self.assertIn("container_image", variables)
        self.assertTrue(variables["local_mode"]["value"])
        self.assertEqual(variables["aws_account_id"]["value"], EXPECTED["account"])
        self.assertEqual(
            variables["container_image"]["value"], EXPECTED["image"]
        )
        self.assertRegex(
            variables["container_image"]["value"],
            r"@sha256:[0-9a-f]{64}$",
        )

    def test_required_aws_components_are_present(self):
        expected = {
            "aws_vpc": 1,
            "aws_subnet": 2,
            "aws_ecr_repository": 1,
            "aws_ecs_cluster": 1,
            "aws_ecs_task_definition": 1,
            "aws_ecs_service": 1,
            "aws_kms_key": 1,
            "aws_secretsmanager_secret": 1,
            "aws_cloudwatch_log_group": 1,
            "aws_iam_role": 3,
            "aws_iam_openid_connect_provider": 1,
            "aws_lb": 1,
            "aws_lb_listener": 1,
            "aws_lb_target_group": 1,
        }
        for resource_type, count in expected.items():
            with self.subTest(resource_type=resource_type):
                self.assertEqual(len(resources_of_type(resource_type)), count)

    def test_ecr_is_immutable_scanned_and_kms_encrypted(self):
        repository = only_resource("aws_ecr_repository")["change"]["after"]
        self.assertEqual(repository["name"], EXPECTED["repository"])
        self.assertEqual(repository["image_tag_mutability"], "IMMUTABLE")
        self.assertTrue(
            repository["image_scanning_configuration"][0]["scan_on_push"]
        )
        encryption = repository["encryption_configuration"][0]
        self.assertEqual(encryption["encryption_type"], "KMS")

    def test_no_long_lived_iam_users_or_access_keys_are_created(self):
        forbidden = {"aws_iam_user", "aws_iam_access_key", "aws_iam_user_policy"}
        actual = {change["type"] for change in managed_resources()}
        self.assertFalse(actual & forbidden, f"forbidden IAM resources: {actual & forbidden}")

    def test_no_secret_value_is_materialized_in_terraform(self):
        self.assertEqual(resources_of_type("aws_secretsmanager_secret_version"), [])
        secret = only_resource("aws_secretsmanager_secret")["change"]["after"]
        self.assertEqual(secret["name"], EXPECTED["secret_name"])
        self.assertEqual(secret["recovery_window_in_days"], 0)

    def test_ecs_is_fargate_and_uses_the_requested_digest(self):
        service = only_resource("aws_ecs_service")["change"]["after"]
        self.assertEqual(service["launch_type"], "FARGATE")
        self.assertEqual(service["desired_count"], 1)
        task = only_resource("aws_ecs_task_definition")["change"]["after"]
        self.assertEqual(task["requires_compatibilities"], ["FARGATE"])
        self.assertEqual(task["network_mode"], "awsvpc")

        configuration = PLAN["configuration"]["root_module"]["resources"]
        task_config = next(
            resource
            for resource in configuration
            if resource["address"] == only_resource("aws_ecs_task_definition")["address"]
        )
        container_image = task_config["expressions"]["container_definitions"]
        self.assertIn("var.container_image", json.dumps(container_image))

    def test_no_unrestricted_security_group_ingress(self):
        for change in resources_of_type("aws_security_group"):
            for ingress in change["change"]["after"].get("ingress", []):
                with self.subTest(resource=change["address"]):
                    self.assertNotEqual(ingress.get("cidr_blocks"), ["0.0.0.0/0"])
                    self.assertNotEqual(ingress.get("ipv6_cidr_blocks"), ["::/0"])

    def test_kms_rotation_and_short_deletion_window_are_enabled(self):
        key = only_resource("aws_kms_key")["change"]["after"]
        self.assertTrue(key["enable_key_rotation"])
        self.assertEqual(key["deletion_window_in_days"], 7)

    def test_outputs_expose_identifiers_but_no_secret_values(self):
        outputs = PLAN.get("planned_values", {}).get("outputs", {})
        for name in (
            "cluster_name",
            "service_name",
            "ecr_repository_url",
            "runtime_secret_arn",
            "github_deploy_role_arn",
            "alb_dns_name",
        ):
            self.assertIn(name, outputs)
        self.assertNotIn("secret_string", json.dumps(outputs))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("plan_json")
    parser.add_argument("--account", required=True)
    parser.add_argument("--image", required=True)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--secret-name", required=True)
    args = parser.parse_args()
    PLAN = json.loads(Path(args.plan_json).read_text(encoding="utf-8"))
    EXPECTED = {
        "account": args.account,
        "image": args.image,
        "repository": args.repository,
        "secret_name": args.secret_name,
    }
    unittest.main(argv=[sys.argv[0]])
