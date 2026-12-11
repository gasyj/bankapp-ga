# -----------------------------------------------------------------------------
# Reusable module: one RDS MySQL database (BANKAPPGA-53).
# Called once for stage and once for prod (see ../../rds.tf), with different settings.
# Always private, encrypted, TLS-only, and the admin password is made and kept
# by AWS in Secrets Manager, so it's never in code or Terraform state.
# -----------------------------------------------------------------------------

# Which subnets this database may use (private ones in 2 AZs, needed for Multi-AZ)
resource "aws_db_subnet_group" "this" {
  name        = "${var.name}-subnets"
  description = "${var.name} - private subnets only"
  subnet_ids  = var.subnet_ids
  tags        = var.tags
}

# MySQL settings: refuse any connection that isn't encrypted (TLS)
resource "aws_db_parameter_group" "this" {
  name        = "${var.name}-mysql84"
  family      = "mysql8.4"
  description = "${var.name} MySQL 8.4 - TLS required"

  parameter {
    name  = "require_secure_transport"
    value = "1"
  }

  tags = var.tags
}

resource "aws_db_instance" "this" {
  identifier     = var.name
  engine         = "mysql"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name                     = var.db_name
  username                    = var.admin_username
  manage_master_user_password = true # AWS makes and stores the password (Secrets Manager)

  allocated_storage = var.allocated_storage
  storage_type      = "gp3"
  storage_encrypted = true # encrypted at rest

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = var.security_group_ids
  parameter_group_name   = aws_db_parameter_group.this.name
  publicly_accessible    = false # never reachable from the internet

  # High availability: a standby copy in the other AZ that takes over automatically
  multi_az = var.multi_az

  # Backups and maintenance (UTC). Backups first, then patching, both at night.
  backup_retention_period    = var.backup_retention_days
  backup_window              = "02:00-03:00"
  maintenance_window         = "sun:03:30-sun:04:30"
  auto_minor_version_upgrade = true # security patches inside 8.4
  copy_tags_to_snapshot      = true

  # Deletion protection: Terraform and the console refuse to delete it until this is turned off
  deletion_protection = var.deletion_protection
  skip_final_snapshot = true # the lab is rebuilt daily; real prod would keep a final snapshot
  apply_immediately   = true

  tags = merge(var.tags, { Name = var.name })
}
