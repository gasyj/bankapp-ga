# -----------------------------------------------------------------------------
# Inputs. Defaults match the architecture diagram; override in terraform.tfvars
# (git-ignored) if needed. No secrets are ever passed as plain variables here.
# -----------------------------------------------------------------------------

variable "project" {
  description = "Name prefix for every resource"
  type        = string
  default     = "bankapp"
}

variable "aws_region" {
  description = "Region for all Regional resources (the account only allows eu-north-1)"
  type        = string
  default     = "eu-north-1"
}

variable "aws_profile" {
  description = "AWS CLI profile used by the provider"
  type        = string
  default     = "default"
}

variable "vpc_cidr" {
  description = "IP range of the VPC"
  type        = string
  default     = "172.16.0.0/16" # 65,536 addresses: room for every subnet we need

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) # fails if it is not a valid CIDR block
    error_message = "vpc_cidr must be a valid IPv4 CIDR block, e.g. 172.16.0.0/16."
  }
}
