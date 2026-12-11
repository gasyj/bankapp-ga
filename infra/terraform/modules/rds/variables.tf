variable "name" {
  description = "Database name in AWS, e.g. bankapp-prod-db"
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets in at least 2 AZs"
  type        = list(string)
}

variable "security_group_ids" {
  description = "Security groups that decide who can connect"
  type        = list(string)
}

variable "instance_class" {
  description = "Database size"
  type        = string
  default     = "db.t4g.micro"
}

variable "engine_version" {
  description = "MySQL version (major.minor; AWS picks the newest patch)"
  type        = string
  default     = "8.4"
}

variable "allocated_storage" {
  description = "Disk size in GB"
  type        = number
  default     = 20
}

variable "db_name" {
  description = "The database (schema) created inside MySQL"
  type        = string
  default     = "bankapp"
}

variable "admin_username" {
  description = "Admin login name (the password is made by AWS)"
  type        = string
  default     = "bankapp_admin"
}

variable "multi_az" {
  description = "Keep a standby copy in a second AZ that takes over on failure"
  type        = bool
  default     = false
}

variable "backup_retention_days" {
  description = "Days of automatic backups to keep (1-35)"
  type        = number
  default     = 1

  validation {
    condition     = var.backup_retention_days >= 1
    error_message = "Automatic backups must stay on (at least 1 day)."
  }
}

variable "deletion_protection" {
  description = "Refuse to delete the database while this is true"
  type        = bool
  default     = false
}

variable "tags" {
  description = "Tags for every resource"
  type        = map(string)
  default     = {}
}
