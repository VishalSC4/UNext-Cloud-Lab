variable "aws_region" {
  type    = string
  default = "ap-south-1"
  validation {
    condition     = var.aws_region == "ap-south-1"
    error_message = "Only ap-south-1 is permitted."
  }
}

variable "project_name" {
  type    = string
  default = "cloud-lab"
}

variable "environment" {
  type    = string
  default = "dev"
}

variable "learner_count" {
  description = "Number of isolated learner environments (1–50). Fully dynamic."
  type        = number
  default     = 3
  validation {
    condition     = var.learner_count >= 1 && var.learner_count <= 50
    error_message = "learner_count must be 1–50."
  }
}

variable "default_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "allowed_instance_types" {
  type    = list(string)
  default = ["t3.micro", "t3.small", "t2.micro", "t2.small"]
}

variable "admin_cidr" {
  description = "CIDR for SSH access to lab instances."
  type        = string
  default     = "0.0.0.0/0"
  validation {
    condition     = can(cidrhost(var.admin_cidr, 0))
    error_message = "Must be a valid CIDR e.g. 1.2.3.4/32 or 0.0.0.0/0"
  }
}

variable "lab_access_cidr" {
  description = "CIDR for lab web app port 8000."
  type        = string
  default     = "0.0.0.0/0"
  validation {
    condition     = can(cidrhost(var.lab_access_cidr, 0))
    error_message = "Must be a valid CIDR."
  }
}

variable "budget_limit_usd" {
  type    = number
  default = 20
}

variable "budget_email" {
  type = string
  validation {
    condition     = can(regex("^[a-zA-Z0-9._%+\\-]+@[a-zA-Z0-9.\\-]+\\.[a-zA-Z]{2,}$", var.budget_email))
    error_message = "Must be a valid email address."
  }
}

variable "lab_ttl_hours" {
  type    = number
  default = 5
  validation {
    condition     = var.lab_ttl_hours >= 1 && var.lab_ttl_hours <= 72
    error_message = "lab_ttl_hours must be 1–72."
  }
}

variable "lab_start_time" {
  description = "ISO-8601 start time set by control plane. Leave empty on first run."
  type        = string
  default     = ""
}

variable "ssh_public_key" {
  description = "SSH public key string. Leave empty to auto-generate per learner."
  type        = string
  default     = ""
}

variable "enable_password_login" {
  type    = bool
  default = false
}

variable "ami_id" {
  description = "AMI override. Empty = auto-discover Ubuntu 22.04 LTS."
  type        = string
  default     = ""
}
