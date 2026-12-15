variable "aws_region" {
  description = "AWS region for every resource."
  type        = string
  default     = "eu-north-1"
}

variable "project" {
  description = "Short name used as prefix for all resources. Must match the bootstrap."
  type        = string
  default     = "sss"
}

variable "github_owner" {
  description = "GitHub user that owns the repositories (only used in tags)."
  type        = string
  default     = "Azzedine022"
}

variable "alert_email" {
  description = "Optional e-mail address for CloudWatch alarms and the weekly report. Empty = no e-mail subscription."
  type        = string
  default     = ""
}

variable "az_count" {
  description = "Number of availability zones (2 keeps costs down, 3 is more robust)."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "Use 2 or 3 availability zones."
  }
}

variable "vpc_cidr" {
  description = "IP range of the VPC."
  type        = string
  default     = "10.20.0.0/16"
}

variable "instance_type" {
  description = "EC2 instance type for the APP servers."
  type        = string
  default     = "t3.micro"
}

variable "asg_min" {
  description = "Minimum (and starting) number of APP servers."
  type        = number
  default     = 2
}

variable "asg_max" {
  description = "Maximum number of APP servers when scaling out."
  type        = number
  default     = 4
}

variable "enable_waf" {
  description = "Attach AWS WAF to the load balancer (about 8 USD/month). Set false to save credit."
  type        = bool
  default     = true
}

variable "app_src_path" {
  description = "Path (relative to this folder) of the application repo, checked out as git submodule."
  type        = string
  default     = "../app-src"
}
