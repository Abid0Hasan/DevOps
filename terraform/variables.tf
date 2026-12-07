variable "github_repository" {
  description = "GitHub repository in owner/name form allowed to assume the deployment role."
  type        = string
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be owner/name."
  }
}

variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Deployment environment, such as staging or production."
  type        = string
  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be staging or production."
  }
}

variable "instance_type" {
  description = "EC2 instance type, configurable for each environment."
  type        = string
  default     = "t3.micro"
}

variable "vpc_id" {
  description = "Optional VPC ID; when null, the account's default VPC is used."
  type        = string
  default     = null
}

variable "public_subnet_id" {
  description = "Optional public subnet ID in the selected VPC; when null, the first VPC subnet is used."
  type        = string
  default     = null
}

variable "allowed_app_cidrs" {
  description = "IPv4 CIDR ranges allowed to access the HTTP application port. Required to avoid unintended public access."
  type        = list(string)
  validation {
    condition     = length(var.allowed_app_cidrs) > 0 && alltrue([for cidr in var.allowed_app_cidrs : can(cidrhost(cidr, 0))])
    error_message = "allowed_app_cidrs must contain one or more valid IPv4 CIDR ranges."
  }
}

variable "app_port" {
  description = "Published application port."
  type        = number
  default     = 8080
}

variable "app_image" {
  description = "Public GHCR image reference to run on first boot, pinned to a tag or SHA."
  type        = string
  validation {
    condition     = can(regex("^ghcr\\.io/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+:[a-zA-Z0-9_.-]+$", var.app_image))
    error_message = "app_image must be a GHCR image with an explicit tag."
  }
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period."
  type        = number
  default     = 14
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 730, 1095, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a supported CloudWatch retention value."
  }
}
