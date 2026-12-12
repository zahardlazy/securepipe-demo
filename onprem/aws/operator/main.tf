# onprem/aws/operator - one IAM user that can run onprem/scripts/aws-demo.sh and nothing else,
# so the demo does not need "aws login" (a login session ends after 12 hours at most).
# Terraform creates only the user and its policy. The access key is made by
# onprem/aws/operator/make-key.sh and goes straight into ~/.aws/credentials, never into a state file.
terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

variable "region" { default = "ap-southeast-2" }
variable "prefix" { default = "securepipe-lab" }

provider "aws" { region = var.region }

data "aws_caller_identity" "me" {}

locals {
  account = data.aws_caller_identity.me.account_id
  # the services the lab stack and the admission hook use, in one region only
  regional = [
    "ecs:*", "ecr:*", "elasticloadbalancing:*", "logs:*", "lambda:*", "secretsmanager:*", "kms:*",
    "ec2:Describe*", "ec2:*Vpc*", "ec2:*Subnet*", "ec2:*SecurityGroup*", "ec2:*InternetGateway*",
    "ec2:*RouteTable*", "ec2:*Route", "ec2:CreateTags", "ec2:DeleteTags",
    "cloudwatch:Describe*", "cloudwatch:Get*", "cloudwatch:List*",
  ]
}

resource "aws_iam_user" "operator" {
  name = "${var.prefix}-operator"
  tags = { purpose = "run onprem/scripts/aws-demo.sh without aws login" }
}

data "aws_iam_policy_document" "operator" {
  statement {
    sid       = "LabServicesInOneRegion"
    actions   = local.regional
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }
  statement {
    sid       = "ReadIdentityAndCredits"
    actions   = ["sts:GetCallerIdentity", "iam:Get*", "iam:List*", "freetier:GetAccountPlanState"]
    resources = ["*"]
  }
  statement {
    sid = "OnlyTheLabRoles"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:TagRole", "iam:UntagRole",
      "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:PassRole",
    ]
    resources = ["arn:aws:iam::${local.account}:role/${var.prefix}-*"]
  }
  statement {
    sid = "OnlyTheGitHubTrust"
    actions = [
      "iam:CreateOpenIDConnectProvider", "iam:DeleteOpenIDConnectProvider", "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:TagOpenIDConnectProvider", "iam:UntagOpenIDConnectProvider", "iam:AddClientIDToOpenIDConnectProvider",
    ]
    resources = ["arn:aws:iam::${local.account}:oidc-provider/token.actions.githubusercontent.com"]
  }
}

resource "aws_iam_user_policy" "operator" {
  name   = "run-aws-demo"
  user   = aws_iam_user.operator.name
  policy = data.aws_iam_policy_document.operator.json
}

output "user" { value = aws_iam_user.operator.name }
