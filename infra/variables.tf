variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-west-2"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "dev"
}

variable "project" {
  description = "Project name used in resource naming"
  type        = string
  default     = "alpha"
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t4g.micro"
}

variable "db_allocated_storage" {
  description = "Initial allocated storage in GB"
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Max autoscaled storage in GB"
  type        = number
  default     = 100
}

variable "lambda_memory" {
  description = "Lambda memory in MB"
  type        = number
  default     = 256
}

variable "lambda_timeout" {
  description = "Lambda timeout in seconds"
  type        = number
  default     = 30
}

variable "migration_ttl_hours" {
  description = "Hours before migration blobs expire in S3"
  type        = number
  default     = 24
}

# ─── Cloudflare (#92) ────────────────────────────────────────────────

variable "cloudflare_api_token" {
  description = <<-EOT
    Cloudflare API token with Zone:Edit on planyr.day. Sourced from
    1Password via infra/.op.env when running `op run -- terraform ...`.
  EOT
  type        = string
  sensitive   = true
}

variable "cloudflare_zone" {
  description = "Cloudflare zone (root DNS domain)"
  type        = string
  default     = "planyr.day"
}

variable "api_domain" {
  description = "Custom domain for the sync/migrate API Gateway"
  type        = string
  default     = "api.planyr.day"
}

# ─── Ops alerting (#65) ──────────────────────────────────────────────

variable "ops_alert_email" {
  description = <<-EOT
    Destination for CloudWatch alarm notifications (silent
    transaction rollbacks, skipped rows in sync_push, Lambda 5xx
    spikes, RDS storage low, Cognito auth failure spikes). AWS
    sends a confirmation email on first apply — must be clicked
    before alarms can deliver.
  EOT
  type        = string
  default     = "adrong@gmail.com"
}

variable "lambda_log_retention_days" {
  description = "CloudWatch log retention for Lambda functions"
  type        = number
  default     = 30
}
