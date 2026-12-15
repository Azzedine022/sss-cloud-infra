variable "aws_region" {
  description = "AWS region for the whole project."
  type        = string
  default     = "eu-north-1"
}

variable "project" {
  description = "Short project name, used as prefix for every resource name."
  type        = string
  default     = "sss"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,10}$", var.project))
    error_message = "Use 2-11 lowercase letters, digits or dashes, starting with a letter."
  }
}

variable "github_owner" {
  description = "GitHub user or organisation that owns both repositories."
  type        = string
}

variable "infra_repo" {
  description = "Name of the infrastructure repository."
  type        = string
  default     = "sss-cloud-infra"
}

variable "app_repo" {
  description = "Name of the application repository."
  type        = string
  default     = "sss-cloud-app"
}

variable "alert_email" {
  description = "Email address that receives budget alerts."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in USD (usage before credits are applied)."
  type        = number
  default     = 20
}

variable "infra_repo_subject_prefix" {
  description = "Immutable OIDC subject prefix of the infra repo, for repos created after 15 July 2026. Copy it from GitHub: repo > Settings > Actions > OIDC (looks like repo:owner@123/sss-cloud-infra@456). Empty = only the classic name-based subject."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^(repo:[^:/@]+@[0-9]+/[^:/@]+@[0-9]+)?$", var.infra_repo_subject_prefix))
    error_message = "Use the exact prefix from GitHub, like repo:owner@123456/sss-cloud-infra@7890123."
  }
}

variable "app_repo_subject_prefix" {
  description = "Same as infra_repo_subject_prefix, for the application repo."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^(repo:[^:/@]+@[0-9]+/[^:/@]+@[0-9]+)?$", var.app_repo_subject_prefix))
    error_message = "Use the exact prefix from GitHub, like repo:owner@123456/sss-cloud-app@7890123."
  }
}
