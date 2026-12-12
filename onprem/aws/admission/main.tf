# Admission control for the AWS extension: an ECS deployment hook that refuses
# images without the pipeline's proofs.  Separate state; infra/ is not touched.
# Run through onprem/scripts/aws-demo.sh, which also attaches it to the service.
terraform {
  required_version = ">= 1.9.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 5.100.0"
    }
  }
}

variable "region" { type = string }
variable "prefix" { type = string }
variable "package" { type = string }

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "securepipe-demo", Environment = "lab", ManagedBy = "terraform", Scope = "isolated-lab" }
  }
}

data "aws_ecr_repository" "app" {
  name = "${var.prefix}-demo"
}

data "aws_caller_identity" "current" {}

locals {
  name    = "${var.prefix}-admission"
  account = data.aws_caller_identity.current.account_id
}

resource "aws_cloudwatch_log_group" "hook" {
  name              = "/aws/lambda/${local.name}"
  retention_in_days = 30
}

resource "aws_iam_role" "hook" {
  name = local.name
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "lambda.amazonaws.com" } }]
  })
}

resource "aws_iam_role_policy" "hook" {
  name = "read-image-proofs"
  role = aws_iam_role.hook.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      { Effect = "Allow", Action = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:DescribeImages", "ecr:ListImageReferrers"], Resource = data.aws_ecr_repository.app.arn },
      # ECS checks this call against the service itself, not only the revision
      { Effect = "Allow", Action = "ecs:DescribeServiceRevisions", Resource = [for t in ["service", "service-revision"] : "arn:aws:ecs:${var.region}:${local.account}:${t}/${var.prefix}-cluster/${var.prefix}-service*"] },
      { Effect = "Allow", Action = "ecs:DescribeTaskDefinition", Resource = "*" }, # AWS offers no narrower scope for this read
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.hook.arn}:*" },
    ]
  })
}

resource "aws_lambda_function" "hook" {
  function_name    = local.name
  role             = aws_iam_role.hook.arn
  runtime          = "nodejs22.x"
  handler          = "index.handler"
  filename         = var.package
  source_code_hash = filebase64sha256(var.package)
  timeout          = 60
  memory_size      = 512
  environment {
    variables = { REPOSITORY = data.aws_ecr_repository.app.repository_url }
  }
  depends_on = [aws_iam_role_policy.hook, aws_cloudwatch_log_group.hook]
}

# ECS assumes this role to call the function
resource "aws_iam_role" "invoke" {
  name = "${local.name}-invoke"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ecs.amazonaws.com" }
      Condition = { StringEquals = { "aws:SourceAccount" = local.account } }
    }]
  })
}

resource "aws_iam_role_policy" "invoke" {
  name = "invoke-admission"
  role = aws_iam_role.invoke.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "lambda:InvokeFunction", Resource = [aws_lambda_function.hook.arn, "${aws_lambda_function.hook.arn}:*"] }]
  })
}

output "function_arn" { value = aws_lambda_function.hook.arn }
output "invoke_role_arn" { value = aws_iam_role.invoke.arn }
output "log_group" { value = aws_cloudwatch_log_group.hook.name }
