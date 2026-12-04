terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 5.100.0"
    }
  }
}

variable "aws_region" {
  description = "AWS region for the isolated lab."
  type        = string
  default     = "ap-southeast-1"

  validation {
    condition     = can(regex("^[a-z]{2}(-[a-z]+)+-[0-9]+$", var.aws_region))
    error_message = "aws_region must be a valid AWS region name."
  }
}

variable "aws_account_id" {
  description = "Explicit lab account. Real mode refuses plans without a 12-digit account ID."
  type        = string
  default     = ""

  validation {
    condition = var.local_mode ? (
      var.aws_account_id == "000000000000"
      ) : (
      can(regex("^[0-9]{12}$", var.aws_account_id))
    )
    error_message = "Use 000000000000 only in local_mode; real mode requires the explicit 12-digit lab account ID."
  }
}

variable "local_mode" {
  description = "Route every AWS API call to the loopback LocalStack endpoint. Never enable against a real account."
  type        = bool
  default     = false
}

variable "local_endpoint" {
  description = "Loopback endpoint used only when local_mode is true."
  type        = string
  default     = "http://127.0.0.1:4566"

  validation {
    condition     = can(regex("^http://(127\\.0\\.0\\.1|localhost)(:[0-9]+)?$", var.local_endpoint))
    error_message = "local_endpoint must be an HTTP loopback address."
  }
}

variable "name_prefix" {
  description = "Lab-only resource name prefix."
  type        = string
  default     = "securepipe-lab"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,29}$", var.name_prefix))
    error_message = "name_prefix must be 3-30 lowercase letters, digits, or hyphens."
  }
}

variable "availability_zones" {
  description = "Two availability zones. Empty selects <region>a and <region>b."
  type        = list(string)
  default     = []

  validation {
    condition     = length(var.availability_zones) == 0 || length(var.availability_zones) == 2
    error_message = "Specify exactly two availability zones, or leave the list empty."
  }
}

variable "vpc_cidr" {
  description = "Non-overlapping lab VPC CIDR."
  type        = string
  default     = "10.42.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr))
    error_message = "vpc_cidr must be a valid IPv4 CIDR."
  }
}

variable "container_image" {
  description = "SecurePipe image pinned by digest. Mutable tags are rejected."
  type        = string

  validation {
    condition     = can(regex("^[^[:space:]]+@sha256:[0-9a-f]{64}$", var.container_image))
    error_message = "container_image must be an image reference ending in @sha256:<64 lowercase hex characters>."
  }
}

variable "desired_count" {
  description = "Number of Fargate tasks in the lab."
  type        = number
  default     = 1

  validation {
    condition     = var.desired_count >= 0 && var.desired_count <= 4 && floor(var.desired_count) == var.desired_count
    error_message = "desired_count must be an integer from 0 through 4."
  }
}

variable "log_retention_days" {
  description = "CloudWatch retention for lab task logs."
  type        = number
  default     = 30

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365], var.log_retention_days)
    error_message = "log_retention_days must be a CloudWatch Logs supported retention value."
  }
}

variable "enable_alb" {
  description = "Create the demo-only ALB. Disabled by default to avoid an unrequested public entrypoint."
  type        = bool
  default     = false
}

variable "alb_ingress_cidrs" {
  description = "Explicit source CIDRs for demo ALB HTTP ingress. No default public access."
  type        = list(string)
  default     = []

  validation {
    condition = var.enable_alb ? (
      length(var.alb_ingress_cidrs) > 0 && alltrue([for cidr in var.alb_ingress_cidrs : can(cidrnetmask(cidr))])
    ) : true
    error_message = "When enable_alb is true, provide at least one explicit IPv4 CIDR."
  }

  validation {
    condition     = !contains(var.alb_ingress_cidrs, "0.0.0.0/0")
    error_message = "0.0.0.0/0 is not permitted for the demo ALB."
  }
}

variable "github_repository" {
  description = "GitHub owner/repository allowed to assume the deployment role."
  type        = string
  default     = "zahardlazy/securepipe-demo"

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must have the form owner/repository."
  }
}

variable "github_ref" {
  description = "Exact Git ref allowed by the OIDC trust policy."
  type        = string
  default     = "refs/heads/main"

  validation {
    condition     = can(regex("^refs/(heads|tags)/[A-Za-z0-9_./-]+$", var.github_ref))
    error_message = "github_ref must be a fully qualified branch or tag ref."
  }
}

variable "github_oidc_subject" {
  description = "Exact OIDC sub claim, for repositories with immutable subjects or jobs bound to an environment. Empty derives repo:<repository>:ref:<ref>."
  type        = string
  default     = ""

  validation {
    condition     = var.github_oidc_subject == "" || can(regex("^repo:[A-Za-z0-9_.@/-]+:(environment|ref):[A-Za-z0-9_./-]+$", var.github_oidc_subject))
    error_message = "github_oidc_subject must be one exact repo:... subject without wildcards."
  }
}

variable "manage_github_oidc_provider" {
  description = "Create the GitHub OIDC provider. Real labs should normally reuse an existing account provider."
  type        = bool
  default     = false
}

variable "github_oidc_provider_arn" {
  description = "Existing GitHub OIDC provider ARN when manage_github_oidc_provider is false."
  type        = string
  default     = ""

  validation {
    condition = var.manage_github_oidc_provider ? (
      can(regex("^[0-9a-fA-F]{40}$", var.github_oidc_thumbprint))
      ) : (
      can(regex("^arn:aws:iam::[0-9]{12}:oidc-provider/token.actions.githubusercontent.com$", var.github_oidc_provider_arn))
    )
    error_message = "Provide a 40-hex GitHub thumbprint when managing the provider, or the exact existing provider ARN otherwise."
  }
}

variable "github_oidc_thumbprint" {
  description = "GitHub OIDC server thumbprint, required only when managing the provider. Verify the current AWS thumbprint before real use."
  type        = string
  default     = ""
}

locals {
  name        = var.name_prefix
  environment = "lab"
  azs         = length(var.availability_zones) > 0 ? var.availability_zones : ["${var.aws_region}a", "${var.aws_region}b"]
  repo_parts  = split("/", var.github_repository)

  common_tags = {
    Project     = "securepipe-demo"
    Environment = local.environment
    ManagedBy   = "terraform"
    Scope       = "isolated-lab"
  }

  oidc_provider_arn = var.manage_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : var.github_oidc_provider_arn
}

provider "aws" {
  region                      = var.aws_region
  allowed_account_ids         = var.local_mode ? [] : [var.aws_account_id]
  access_key                  = var.local_mode ? "test" : null
  secret_key                  = var.local_mode ? "test" : null
  skip_credentials_validation = var.local_mode
  skip_metadata_api_check     = var.local_mode
  skip_requesting_account_id  = var.local_mode
  skip_region_validation      = var.local_mode

  dynamic "endpoints" {
    for_each = var.local_mode ? [1] : []
    content {
      ec2                  = var.local_endpoint
      ecr                  = var.local_endpoint
      ecs                  = var.local_endpoint
      elasticloadbalancing = var.local_endpoint
      iam                  = var.local_endpoint
      kms                  = var.local_endpoint
      logs                 = var.local_endpoint
      secretsmanager       = var.local_endpoint
      sts                  = var.local_endpoint
    }
  }
}
