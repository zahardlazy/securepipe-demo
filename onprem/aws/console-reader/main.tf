# onprem/aws/console-reader - one IAM user that the operations console uses to READ what happened on AWS:
# the admission hook's decisions and the ECS deployments of the lab service. It cannot deploy, start,
# stop or delete anything. Terraform creates only the user and its policy; the access key is made by
# make-key.sh and goes straight into ~/.aws/credentials (profile securepipe-console), never into a state file.
terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

variable "region" { default = "ap-southeast-2" }
variable "prefix" { default = "securepipe-lab" }

provider "aws" { region = var.region }

data "aws_caller_identity" "me" {}

locals { account = data.aws_caller_identity.me.account_id }

resource "aws_iam_user" "reader" {
  name = "${var.prefix}-console-reader"
  tags = { purpose = "read-only: admission hook log and ECS deployments for onprem/console" }
}

data "aws_iam_policy_document" "reader" {
  statement {
    sid       = "ReadTheHookLog"
    actions   = ["logs:FilterLogEvents"]
    resources = ["arn:aws:logs:${var.region}:${local.account}:log-group:/aws/lambda/${var.prefix}-admission:*"]
  }
  statement {
    sid       = "ReadTheServiceAndItsDeployments"
    actions   = ["ecs:DescribeServices", "ecs:ListServiceDeployments", "ecs:DescribeServiceDeployments"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }
}

resource "aws_iam_user_policy" "reader" {
  name   = "console-read-only"
  user   = aws_iam_user.reader.name
  policy = data.aws_iam_policy_document.reader.json
}

output "user" { value = aws_iam_user.reader.name }
