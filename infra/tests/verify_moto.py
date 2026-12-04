#!/usr/bin/env python3
"""API-level acceptance tests, executed inside the Moto Server container."""

import argparse
import json
import re
import unittest
from urllib.parse import unquote

import boto3
from botocore.config import Config


ARGS = None
ENDPOINT = "http://127.0.0.1:4566"


def client(service):
    return boto3.client(
        service,
        endpoint_url=ENDPOINT,
        region_name=ARGS.region,
        aws_access_key_id="test",
        aws_secret_access_key="test",
        config=Config(retries={"max_attempts": 0}),
    )


def role_policy(role_name, policy_name):
    response = client("iam").get_role_policy(
        RoleName=role_name, PolicyName=policy_name
    )
    return json.loads(unquote(response["PolicyDocument"]))


class MotoAcceptanceTests(unittest.TestCase):
    def test_caller_identity_is_the_isolated_emulated_account(self):
        identity = client("sts").get_caller_identity()
        self.assertEqual(identity["Account"], ARGS.account)

    def test_ecr_is_immutable_scanned_and_encrypted(self):
        response = client("ecr").describe_repositories(
            repositoryNames=[ARGS.repository]
        )
        self.assertEqual(len(response["repositories"]), 1)
        repository = response["repositories"][0]
        self.assertEqual(repository["repositoryName"], ARGS.repository)
        self.assertEqual(repository["imageTagMutability"], "IMMUTABLE")
        self.assertTrue(repository["imageScanningConfiguration"]["scanOnPush"])
        self.assertEqual(
            repository["encryptionConfiguration"]["encryptionType"], "KMS"
        )
        self.assertEqual(
            repository["encryptionConfiguration"]["kmsKey"], ARGS.kms_key_arn
        )

    def test_kms_key_rotates_and_is_enabled(self):
        response = client("kms").describe_key(KeyId=ARGS.kms_key_arn)
        metadata = response["KeyMetadata"]
        self.assertEqual(metadata["Enabled"], True)
        self.assertEqual(metadata["KeyState"], "Enabled")
        rotation = client("kms").get_key_rotation_status(KeyId=ARGS.kms_key_arn)
        self.assertTrue(rotation["KeyRotationEnabled"])

    def test_ecs_task_uses_a_digest_and_injects_the_runtime_secret(self):
        response = client("ecs").describe_task_definition(
            taskDefinition=ARGS.task_family
        )
        task = response["taskDefinition"]
        self.assertEqual(task["requiresCompatibilities"], ["FARGATE"])
        self.assertEqual(task["networkMode"], "awsvpc")
        self.assertEqual(len(task["containerDefinitions"]), 1)
        container = task["containerDefinitions"][0]
        self.assertEqual(container["image"], ARGS.image)
        self.assertRegex(container["image"], r"@sha256:[0-9a-f]{64}$")
        self.assertEqual(container["portMappings"][0]["containerPort"], 5000)
        self.assertEqual(container["secrets"][0]["valueFrom"], ARGS.secret_arn)
        self.assertEqual(container["logConfiguration"]["logDriver"], "awslogs")

    def test_ecs_service_is_lab_scoped_and_has_no_public_task_ingress(self):
        response = client("ecs").describe_services(
            cluster=ARGS.cluster, services=[ARGS.service]
        )
        service = response["services"][0]
        self.assertEqual(service["status"], "ACTIVE")
        self.assertEqual(service["desiredCount"], 1)
        self.assertEqual(service["launchType"], "FARGATE")
        network = service["networkConfiguration"]["awsvpcConfiguration"]
        self.assertEqual(len(network["subnets"]), 2)
        self.assertTrue(network["assignPublicIp"])

        ec2 = client("ec2")
        task_security_groups = ec2.describe_security_groups(
            GroupIds=network["securityGroups"]
        )["SecurityGroups"]
        for group in task_security_groups:
            for ingress in group.get("IpPermissions", []):
                for cidr in ingress.get("IpRanges", []):
                    self.assertNotEqual(cidr.get("CidrIp"), "0.0.0.0/0")

    def test_alb_is_the_only_demo_entrypoint_and_is_loopback_scoped(self):
        response = client("elbv2").describe_load_balancers(
            Names=[ARGS.alb_name]
        )
        self.assertEqual(len(response["LoadBalancers"]), 1)
        alb = response["LoadBalancers"][0]
        self.assertEqual(alb["Type"], "application")
        self.assertEqual(alb["Scheme"], "internet-facing")

        ec2 = client("ec2")
        groups = ec2.describe_security_groups(GroupIds=alb["SecurityGroups"])[
            "SecurityGroups"
        ]
        ingress_cidrs = [
            cidr["CidrIp"]
            for group in groups
            for permission in group.get("IpPermissions", [])
            for cidr in permission.get("IpRanges", [])
        ]
        self.assertEqual(ingress_cidrs, ["127.0.0.1/32"])

    def test_runtime_secret_has_metadata_but_no_stored_value(self):
        response = client("secretsmanager").describe_secret(SecretId=ARGS.secret_arn)
        self.assertEqual(response["ARN"], ARGS.secret_arn)
        self.assertEqual(response["KmsKeyId"], ARGS.kms_key_arn)
        versions = client("secretsmanager").list_secret_versions(
            SecretId=ARGS.secret_arn, IncludeDeprecated=True
        )["Versions"]
        self.assertFalse(
            [version for version in versions if "AWSCURRENT" in version.get("VersionStages", [])]
        )

    def test_github_oidc_trust_is_exact_and_has_no_wildcard_subject(self):
        iam = client("iam")
        provider = iam.get_open_id_connect_provider(
            OpenIDConnectProviderArn=ARGS.oidc_provider_arn
        )["OpenIDConnectProvider"]
        self.assertEqual(provider["Url"], "https://token.actions.githubusercontent.com")
        self.assertEqual(provider["ClientIDList"], ["sts.amazonaws.com"])

        role = iam.get_role(RoleName=ARGS.deploy_role)["Role"]
        trust = json.loads(unquote(role["AssumeRolePolicyDocument"]))
        statement = trust["Statement"][0]
        self.assertEqual(statement["Action"], "sts:AssumeRoleWithWebIdentity")
        self.assertEqual(
            statement["Principal"]["Federated"], ARGS.oidc_provider_arn
        )
        conditions = statement["Condition"]
        self.assertEqual(
            conditions["StringEquals"][
                "token.actions.githubusercontent.com:aud"
            ],
            "sts.amazonaws.com",
        )
        self.assertEqual(
            conditions["StringEquals"][
                "token.actions.githubusercontent.com:sub"
            ],
            f"repo:{ARGS.repository_owner}/{ARGS.repository_name}:ref:refs/heads/main",
        )
        self.assertNotIn("*", json.dumps(statement))

    def test_github_deploy_role_is_least_privilege(self):
        iam = client("iam")
        policies = iam.list_role_policies(RoleName=ARGS.deploy_role)["PolicyNames"]
        self.assertEqual(policies, ["deploy"])
        document = role_policy(ARGS.deploy_role, "deploy")
        for statement in document["Statement"]:
            actions = statement["Action"]
            if isinstance(actions, str):
                actions = [actions]
            self.assertNotIn("*", actions)
            self.assertNotIn("iam:*", actions)
            if statement["Resource"] == "*":
                self.assertEqual(actions, ["ecr:GetAuthorizationToken"])

    def test_logs_and_vpc_match_the_lab_configuration(self):
        logs = client("logs")
        response = logs.describe_log_groups(logGroupNamePrefix=ARGS.log_group)
        groups = [group for group in response["logGroups"] if group["logGroupName"] == ARGS.log_group]
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["retentionInDays"], 30)
        self.assertEqual(groups[0]["kmsKeyId"], ARGS.kms_key_arn)

        vpc = client("ec2").describe_vpcs(VpcIds=[ARGS.vpc_id])["Vpcs"][0]
        self.assertEqual(vpc["CidrBlock"], "10.42.0.0/16")
        tags = {tag["Key"]: tag["Value"] for tag in vpc["Tags"]}
        self.assertEqual(tags["Project"], "securepipe-demo")
        self.assertEqual(tags["Environment"], "lab")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    for name in (
        "account",
        "region",
        "image",
        "repository",
        "secret_arn",
        "kms_key_arn",
        "task_family",
        "cluster",
        "service",
        "alb_name",
        "oidc_provider_arn",
        "deploy_role",
        "repository_owner",
        "repository_name",
        "log_group",
        "vpc_id",
    ):
        parser.add_argument(f"--{name.replace('_', '-')}", required=True)
    ARGS = parser.parse_args()
    unittest.main(argv=[__name__])
