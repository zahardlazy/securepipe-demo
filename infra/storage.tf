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

  statement {
    sid    = "CloudWatchLogsUseOnlyThroughTheLabRegion"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["logs.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [var.aws_account_id]
    }
  }

  statement {
    sid    = "SecretsManagerUseOnlyThroughTheLabRegion"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [var.aws_account_id]
    }
  }

  statement {
    sid    = "ECRUseOnlyThroughTheLabRegion"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
    ]
    resources = ["*"]

    principals {
      type        = "Service"
      identifiers = ["ecr.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ecr.${var.aws_region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [var.aws_account_id]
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
  name                    = "${local.name}/runtime/demo-token"
  description             = "Runtime token injected into the SecurePipe Fargate task; value is provisioned outside Terraform"
  kms_key_id              = aws_kms_key.lab.arn
  recovery_window_in_days = 7

  tags = merge(local.common_tags, {
    Name = "${local.name}-runtime-token"
  })
}
