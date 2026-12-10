# -----------------------------------------------------------------------------
# BANKAPPGA-21: Nexus server (stores the app's build artifacts and Docker images).
# Private subnet, no public IP. Nexus runs in Docker, with its data on a separate disk.
# It sets itself up on first boot (see infra/nexus/setup.sh):
# new admin password, no anonymous access, Maven + Docker repositories,
# and two service users (jenkins = upload, puller = download images only).
# -----------------------------------------------------------------------------

locals {
  nexus_registry = "${local.private_ips.nexus}:8082" # Docker registry address used by Jenkins and the app hosts
}

# --- Secrets (created empty; the server fills them in) ------------------------------

resource "aws_secretsmanager_secret" "nexus_admin" {
  name                    = "${var.project}/nexus/admin"
  description             = "Nexus admin login - made by the server on first boot"
  recovery_window_in_days = 0
}

# Jenkins' Nexus login. The tags make the AWS Secrets Manager plugin show it in Jenkins
# as a username + password credential with the ID "bankapp-nexus-jenkins".
resource "aws_secretsmanager_secret" "nexus_jenkins" {
  name                    = "${var.project}-nexus-jenkins"
  description             = "Nexus login for Jenkins (upload only)"
  recovery_window_in_days = 0

  tags = {
    "jenkins:credentials:type"     = "usernamePassword"
    "jenkins:credentials:username" = "jenkins"
  }
}

# Login the app hosts use to pull images (read only)
resource "aws_secretsmanager_secret" "nexus_puller" {
  name                    = "${var.project}/nexus/puller"
  description             = "Nexus login for the app hosts (pull images only)"
  recovery_window_in_days = 0
}

# --- IAM role ------------------------------------------------------------------------

resource "aws_iam_role" "nexus" {
  name               = "${var.project}-nexus-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "nexus_ssm" {
  role       = aws_iam_role.nexus.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Only allowed to write its three secrets
data "aws_iam_policy_document" "nexus" {
  statement {
    actions = ["secretsmanager:PutSecretValue"]
    resources = [
      aws_secretsmanager_secret.nexus_admin.arn,
      aws_secretsmanager_secret.nexus_jenkins.arn,
      aws_secretsmanager_secret.nexus_puller.arn,
    ]
  }
}

resource "aws_iam_role_policy" "nexus" {
  name   = "${var.project}-nexus-policy"
  role   = aws_iam_role.nexus.id
  policy = data.aws_iam_policy_document.nexus.json
}

resource "aws_iam_instance_profile" "nexus" {
  name = "${var.project}-nexus-profile"
  role = aws_iam_role.nexus.name
}

# --- First-boot setup ------------------------------------------------------------------

locals {
  nexus_user_data = join("\n", ["#cloud-config", yamlencode({
    hostname                  = "${var.project}-nexus"
    preserve_hostname         = false
    prefer_fqdn_over_hostname = false

    packages = ["docker", "jq"]

    write_files = [{
      path        = "/usr/local/bin/nexus-setup.sh"
      permissions = "0700"
      content = templatefile("${path.module}/../nexus/setup.sh", {
        region         = var.aws_region
        admin_secret   = aws_secretsmanager_secret.nexus_admin.name
        jenkins_secret = aws_secretsmanager_secret.nexus_jenkins.name
        puller_secret  = aws_secretsmanager_secret.nexus_puller.name
        accept_eula    = var.nexus_accept_eula
      })
    }]

    runcmd = [["bash", "/usr/local/bin/nexus-setup.sh"]]
  })])
}

# --- The server --------------------------------------------------------------------------

resource "aws_instance" "nexus" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.nexus_instance_type # 4 GB memory
  subnet_id              = aws_subnet.private["a"].id
  private_ip             = local.private_ips.nexus
  vpc_security_group_ids = [aws_security_group.main["nexus"].id]
  key_name               = aws_key_pair.main.key_name
  iam_instance_profile   = aws_iam_instance_profile.nexus.name

  user_data                   = local.nexus_user_data
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  # Separate disk for the artifacts and images. The Backup tag tells AWS (DLM) to snapshot it daily.
  ebs_block_device {
    device_name           = "/dev/sdf"
    volume_type           = "gp3"
    volume_size           = 30
    encrypted             = true
    delete_on_termination = true

    tags = {
      Name   = "${var.project}-nexus-data"
      Backup = "nexus-daily"
    }
  }

  tags = {
    Name = "${var.project}-nexus"
    Role = "nexus"
  }

  lifecycle {
    ignore_changes = [ami]
  }
}

# --- Backups: daily snapshots of the Nexus data disk, kept for 7 days -----------------------
# DLM (Data Lifecycle Manager) is AWS's built-in snapshot scheduler.
# Snapshots are kept even after terraform destroy, so data can be restored onto a new disk.

data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${var.project}-dlm-role"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "nexus" {
  description        = "${var.project} Nexus data - daily snapshots - keep 7" # letters, numbers, spaces, _ and - only
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Backup = "nexus-daily" }

    schedule {
      name      = "daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["12:00"] # UTC, midday, while the lab is usually running
      }

      retain_rule {
        count = 7
      }
    }
  }
}
