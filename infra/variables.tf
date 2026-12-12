variable "aws_region" {
  description = "AWS region for every lab resource."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project name, used in resource names and the Project tag."
  type        = string
  default     = "aws-k8s-delivery-lab"
}

variable "owner" {
  description = "Owner tag value."
  type        = string
  default     = "ansh-saini"
}

variable "ttl" {
  description = "TTL tag value: a reminder that this lab is meant to be destroyed."
  type        = string
  default     = "weekend-lab"
}

variable "my_ip" {
  description = "Your public IPv4 address as a single-host CIDR, e.g. 203.0.113.45/32 (find it with `curl -s https://checkip.amazonaws.com`)."
  type        = string

  validation {
    condition     = can(regex("^(\\d{1,3}\\.){3}\\d{1,3}/32$", var.my_ip)) && can(cidrhost(var.my_ip, 0))
    error_message = "my_ip must be a single IPv4 address in /32 CIDR form, e.g. 203.0.113.45/32."
  }
}

variable "alert_email" {
  description = "Email that receives CloudWatch alarm and AWS Budget notifications (confirm the SNS email after apply)."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be a valid email address."
  }
}

variable "github_repo" {
  description = "GitHub repository allowed to assume the CI roles, as owner/name (case must match GitHub)."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repo))
    error_message = "github_repo must look like owner/repository."
  }
}

variable "github_branch" {
  description = "Only workflows running on this branch can assume the CI roles."
  type        = string
  default     = "main"
}

variable "create_github_oidc_provider" {
  description = "Set to false if your AWS account already has the token.actions.githubusercontent.com OIDC provider (only one is allowed per account)."
  type        = bool
  default     = true
}

variable "vpc_cidr" {
  description = "CIDR block for the lab VPC."
  type        = string
  default     = "10.42.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the single k3s node. Restricted to small types as a cost guardrail."
  type        = string
  default     = "t3.small"

  validation {
    condition     = contains(["t3.micro", "t3.small"], var.instance_type)
    error_message = "instance_type must be t3.micro or t3.small (cost guardrail)."
  }
}

variable "k3s_version" {
  description = "Pinned k3s release installed on the node."
  type        = string
  default     = "v1.31.4+k3s1"
}

variable "ssh_public_key" {
  description = "Optional SSH public key for Ansible. Empty = no key pair and no port 22 rule (SSM-only access)."
  type        = string
  default     = ""
}

variable "allow_public_http" {
  description = "true = port 80 open to the internet (shareable demo URL). false = port 80 only from my_ip."
  type        = bool
  default     = true
}

variable "monthly_budget_usd" {
  description = "AWS Budget limit in USD. Email alerts at 80% actual and 100% forecasted spend."
  type        = number
  default     = 5

  validation {
    condition     = var.monthly_budget_usd > 0 && var.monthly_budget_usd <= 20
    error_message = "monthly_budget_usd must be between 0 and 20 for this lab."
  }
}
