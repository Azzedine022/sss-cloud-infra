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
