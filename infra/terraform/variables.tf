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

# --- BANKAPPGA-5: subnets ----------------------------------------------------

variable "azs" {
  description = "Availability Zones to spread subnets across (2 = survives one AZ failure)"
  type        = list(string)
  default     = ["eu-north-1a", "eu-north-1b"]
}

variable "public_subnet_cidrs" {
  description = "One public subnet range per AZ, same order as var.azs"
  type        = list(string)
  default     = ["172.16.1.0/24", "172.16.2.0/24"]

  validation {
    condition     = length(var.public_subnet_cidrs) == length(var.azs)
    error_message = "Give exactly one public subnet CIDR per AZ."
  }
}

variable "private_subnet_cidrs" {
  description = "One private subnet range per AZ, same order as var.azs"
  type        = list(string)
  default     = ["172.16.3.0/24", "172.16.4.0/24"]

  validation {
    condition     = length(var.private_subnet_cidrs) == length(var.azs)
    error_message = "Give exactly one private subnet CIDR per AZ."
  }
}

# --- BANKAPPGA-8: NAT gateways ------------------------------------------------

variable "single_nat_gateway" {
  description = "true = one NAT gateway shared by all private subnets (cheaper); false = one per AZ (survives an AZ failure)"
  type        = bool
  default     = false # one NAT per AZ, as in the architecture diagram
}

# --- BANKAPPGA-9: security groups ---------------------------------------------

variable "admin_cidr" {
  description = "Your public IP as /32: the only address allowed to SSH to the bastion. Set it in terraform.tfvars (git-ignored)."
  type        = string
  # no default on purpose: Terraform refuses to plan until you set it

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && var.admin_cidr != "0.0.0.0/0"
    error_message = "admin_cidr must be a valid CIDR such as 203.0.113.10/32, and never 0.0.0.0/0."
  }
}

# --- BANKAPPGA-10: key pair ---------------------------------------------------

variable "public_key_path" {
  description = "Path to the PUBLIC half of the SSH key made with ssh-keygen. The private key never leaves your machine."
  type        = string
  default     = "~/.ssh/bankapp.pub"
}

# --- BANKAPPGA-11: bastion host -----------------------------------------------

variable "bastion_instance_type" {
  description = "Bastion size: it only forwards SSH, so the smallest free-tier type is enough"
  type        = string
  default     = "t3.micro"
}

# --- BANKAPPGA-12: Ansible server -------------------------------------------------

variable "ansible_instance_type" {
  description = "Ansible server size: it only runs playbooks, so a small free-tier type is enough"
  type        = string
  default     = "t3.micro"
}

# --- BANKAPPGA-16: Docker hosts ----------------------------------------------------

variable "app_instance_type" {
  description = "Docker host size (free tier)"
  type        = string
  default     = "t3.micro"
}

variable "db_instance_class" {
  description = "RDS MySQL size (free tier)"
  type        = string
  default     = "db.t4g.micro"
}

variable "prod_db_multi_az" {
  description = "Prod database keeps a standby in the second AZ (BANKAPPGA-53)"
  type        = bool
  default     = true
}

variable "prod_db_deletion_protection" {
  description = "Refuse to delete the prod database. Set to false (and apply) before the nightly destroy"
  type        = bool
  default     = true
}

variable "app_host_count" {
  description = "How many Docker hosts per environment. Prod has 2 so it survives losing one."
  type        = map(number)
  default = {
    stage = 1
    prod  = 2
  }
}

# --- BANKAPPGA-19: Jenkins ---------------------------------------------------------

variable "jenkins_instance_type" {
  description = "Jenkins size: 2 vCPU and 4 GB memory, free-tier eligible"
  type        = string
  default     = "c7i-flex.large"
}

# --- BANKAPPGA-20: SonarQube --------------------------------------------------------

variable "sonarqube_instance_type" {
  description = "SonarQube size: 2 vCPU and 8 GB memory (SonarQube + search engine + database), free-tier eligible"
  type        = string
  default     = "m7i-flex.large"
}

# --- BANKAPPGA-21: Nexus ---------------------------------------------------------------

variable "nexus_instance_type" {
  description = "Nexus size: 2 vCPU and 4 GB memory, free-tier eligible"
  type        = string
  default     = "c7i-flex.large"
}

variable "nexus_accept_eula" {
  description = "Set to true to accept the Sonatype Nexus Community Edition licence (EULA) on first boot. Uploads are blocked until it is accepted."
  type        = bool
  default     = false
}
