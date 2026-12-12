# -----------------------------------------------------------------------------
# BANKAPPGA-53: RDS MySQL for stage and prod, from one reusable module (modules/rds).
# Separate databases, separate secrets, separate firewalls.
#
#                 stage                  prod
#   Multi-AZ      no (cheaper)           yes: standby in the other AZ
#   Backups       1 day                  1 day (the free plan's maximum; real prod: 7-35 days)
#   Deletion      off                    ON (turn off before the nightly destroy, see README)
#   protection
# -----------------------------------------------------------------------------

locals {
  db_settings = {
    stage = { multi_az = false, backup_days = 1, deletion_protection = false }
    # backup_days = 1: AWS refused 7 on the free plan (FreeTierRestrictionError, 11 Dec 2026)
    prod = { multi_az = var.prod_db_multi_az, backup_days = 1, deletion_protection = var.prod_db_deletion_protection }
  }
}

module "db" {
  source   = "./modules/rds"
  for_each = local.db_settings

  name               = "${var.project}-${each.key}-db"
  subnet_ids         = [for s in aws_subnet.private : s.id]
  security_group_ids = [aws_security_group.main["db-${each.key}"].id] # only this environment's app (and the DB-users Lambda)
  instance_class     = var.db_instance_class

  multi_az              = each.value.multi_az
  backup_retention_days = each.value.backup_days
  deletion_protection   = each.value.deletion_protection

  tags = { Env = each.key }
}

# Where each environment's database is, for the deploy playbook (BANKAPPGA-15).
# The Docker hosts read these at deploy time, so nothing is copied by hand after a rebuild.
# Plain String: an address and an ARN aren't secrets. The password stays in Secrets Manager.
resource "aws_ssm_parameter" "db_endpoint" {
  for_each = module.db

  name  = "/${var.project}/${each.key}/db/endpoint"
  type  = "String"
  value = each.value.address
}

resource "aws_ssm_parameter" "db_secret_arn" {
  for_each = module.db

  name  = "/${var.project}/${each.key}/db/secret-arn"
  type  = "String"
  value = each.value.secret_arn
}
