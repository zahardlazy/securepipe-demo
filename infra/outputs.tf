output "aws_account_id" {
  description = "Account that owns the lab resources."
  value       = var.aws_account_id
}

output "aws_region" {
  description = "Region containing the lab resources."
  value       = var.aws_region
}

output "local_mode" {
  description = "True only when Terraform targeted the loopback AWS emulator."
  value       = var.local_mode
}

output "vpc_id" {
  description = "Isolated lab VPC identifier."
  value       = aws_vpc.lab.id
}

output "cluster_name" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.lab.name
}

output "service_name" {
  description = "ECS service name."
  value       = aws_ecs_service.demo.name
}

output "task_family" {
  description = "ECS task definition family."
  value       = aws_ecs_task_definition.demo.family
}

output "container_image" {
  description = "Digest-pinned image configured on the task definition."
  value       = var.container_image
}

output "ecr_repository_name" {
  description = "ECR repository name."
  value       = aws_ecr_repository.demo.name
}

output "ecr_repository_url" {
  description = "ECR repository URL used by the build pipeline."
  value       = aws_ecr_repository.demo.repository_url
}

output "kms_key_arn" {
  description = "Lab KMS key ARN; this is an identifier, not secret material."
  value       = aws_kms_key.lab.arn
}

output "log_group_name" {
  description = "CloudWatch Logs group for the ECS task."
  value       = aws_cloudwatch_log_group.ecs.name
}

output "runtime_secret_arn" {
  description = "Runtime secret metadata ARN. No secret value is stored in Terraform."
  value       = aws_secretsmanager_secret.runtime.arn
}

output "github_oidc_provider_arn" {
  description = "GitHub OIDC provider used by the keyless deployment role."
  value       = local.oidc_provider_arn
}

output "github_deploy_role_name" {
  description = "IAM role GitHub Actions assumes without static AWS keys."
  value       = aws_iam_role.github_deploy.name
}

output "github_deploy_role_arn" {
  description = "IAM role ARN to configure as the GitHub AWS_DEPLOY_ROLE_ARN variable."
  value       = aws_iam_role.github_deploy.arn
}

output "alb_name" {
  description = "Demo ALB name, or an empty string when the ALB is disabled."
  value       = var.enable_alb ? aws_lb.demo[0].name : ""
}

output "alb_dns_name" {
  description = "Demo ALB DNS name, or an empty string when the ALB is disabled."
  value       = var.enable_alb ? aws_lb.demo[0].dns_name : ""
}
