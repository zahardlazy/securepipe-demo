data "aws_iam_policy_document" "kms" {
  statement {
    sid       = "LabAccountAdministration"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.aws_account_id}:root"]
    }
  }

  # CloudWatch Logs is the only service that calls KMS as itself. Secrets Manager
  # and ECR act with the caller's permissions (and grants), so the account
  # statement above plus the IAM policies cover them; they have no regional
  # service principal and real KMS rejects a policy that names one.
  statement {
    sid    = "CloudWatchLogsForLabLogGroups"
    effect = "Allow"
    actions = [
      "kms:Decrypt*",
      "kms:Describe*",
      "kms:Encrypt*",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:*${var.name_prefix}*"]
    }
  }
}

resource "aws_kms_key" "lab" {
  description             = "Encryption key for the isolated SecurePipe ECR, logs, and runtime secret"
  deletion_window_in_days = 7
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms.json
  multi_region            = false

  tags = merge(local.common_tags, {
    Name = "${local.name}-key"
  })
}

resource "aws_kms_alias" "lab" {
  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.lab.key_id
}

resource "aws_ecr_repository" "demo" {
  name                 = "${local.name}-demo"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.lab.arn
  }

  tags = merge(local.common_tags, {
    Name = "${local.name}-demo"
  })
}

resource "aws_ecr_lifecycle_policy" "demo" {
  repository = aws_ecr_repository.demo.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Retain only the 30 newest lab images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 30
      }
      action = {
        type = "expire"
      }
    }]
  })
}

resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/securepipe/ecs/${local.name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.lab.arn

  tags = merge(local.common_tags, {
    Name = "${local.name}-ecs-logs"
  })
}

resource "aws_secretsmanager_secret" "runtime" {
  name        = "${local.name}/runtime/demo-token"
  description = "Runtime token injected into the SecurePipe Fargate task; value is provisioned outside Terraform"
  kms_key_id  = aws_kms_key.lab.arn
  # no value lives in Terraform, and a pending deletion would block the next "up"
  recovery_window_in_days = 0

  tags = merge(local.common_tags, {
    Name = "${local.name}-runtime-token"
  })
}
