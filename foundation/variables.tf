variable "region" {
  description = "AWS region for everything in this stack"
  type        = string
  default     = "us-east-2"
}

variable "your_ip_cidr" {
  description = "Your public IP as /32 (curl https://checkip.amazonaws.com). Only this IP and GitHub can reach Jenkins."
  type        = string
}

variable "users" {
  description = "IAM users to create, mapped to their group: admins, developers or readonly"
  type        = map(string)

  validation {
    condition     = alltrue([for g in values(var.users) : contains(["admins", "developers", "readonly"], g)])
    error_message = "Each user's group must be one of: admins, developers, readonly."
  }
}

variable "budget_email" {
  description = "Email address for AWS Budgets alerts"
  type        = string
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in USD; alerts fire at 50%, 80% and a forecast of 100%"
  type        = number
  default     = 20
}

variable "jenkins_instance_type" {
  type    = string
  default = "t3.small"
}

variable "agent_instance_type" {
  description = "Terraform server / Jenkins agent; Docker builds and EKS plans need 4 GB"
  type        = string
  default     = "t3.medium"
}
