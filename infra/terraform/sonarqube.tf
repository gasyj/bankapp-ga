# -----------------------------------------------------------------------------
# BANKAPPGA-20: SonarQube server (code quality and security checks).
# Private subnet, no public IP. SonarQube and its PostgreSQL database run in Docker.
# It sets itself up on first boot (see infra/sonarqube/setup.sh):
# new admin password, the bankapp project, a token for Jenkins and a webhook to Jenkins.
# -----------------------------------------------------------------------------

# --- Secrets (created empty; the server fills them in) ------------------------------

resource "aws_secretsmanager_secret" "sonarqube_admin" {
  name                    = "${var.project}/sonarqube/admin"
  description             = "SonarQube admin login - made by the server on first boot"
  recovery_window_in_days = 0 # so tomorrow's apply can reuse the name
}

# The token Jenkins uses. The tag lets Jenkins' AWS Secrets Manager plugin
# show it as a Jenkins credential, without me copying it anywhere.
resource "aws_secretsmanager_secret" "sonarqube_token" {
  name                    = "${var.project}-sonarqube-token" # also the credential ID in Jenkins
  description             = "SonarQube token that can only analyse the bankapp project"
  recovery_window_in_days = 0

  tags = {
    "jenkins:credentials:type" = "string"
  }
}

# --- IAM role ------------------------------------------------------------------------

resource "aws_iam_role" "sonarqube" {
  name               = "${var.project}-sonarqube-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "sonarqube_ssm" {
  role       = aws_iam_role.sonarqube.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Only allowed to write its two secrets
data "aws_iam_policy_document" "sonarqube" {
  statement {
    actions = ["secretsmanager:PutSecretValue"]
    resources = [
      aws_secretsmanager_secret.sonarqube_admin.arn,
      aws_secretsmanager_secret.sonarqube_token.arn,
    ]
  }
}

resource "aws_iam_role_policy" "sonarqube" {
  name   = "${var.project}-sonarqube-policy"
  role   = aws_iam_role.sonarqube.id
  policy = data.aws_iam_policy_document.sonarqube.json
}

resource "aws_iam_instance_profile" "sonarqube" {
  name = "${var.project}-sonarqube-profile"
  role = aws_iam_role.sonarqube.name
}

# --- First-boot setup ------------------------------------------------------------------

locals {
  sonarqube_user_data = join("\n", ["#cloud-config", yamlencode({
    hostname                  = "${var.project}-sonarqube"
    preserve_hostname         = false
    prefer_fqdn_over_hostname = false

    packages = ["docker", "jq"]

    write_files = [
      { path = "/etc/sysctl.d/99-sonarqube.conf", content = file("${path.module}/../sonarqube/sysctl.conf") },
      {
        path        = "/usr/local/bin/sonarqube-setup.sh"
        permissions = "0700"
        content = templatefile("${path.module}/../sonarqube/setup.sh", {
          region       = var.aws_region
          admin_secret = aws_secretsmanager_secret.sonarqube_admin.name
          token_secret = aws_secretsmanager_secret.sonarqube_token.name
          jenkins_ip   = local.private_ips.jenkins
        })
      },
    ]

    runcmd = [["bash", "/usr/local/bin/sonarqube-setup.sh"]]
  })])
}

# --- The server --------------------------------------------------------------------------

resource "aws_instance" "sonarqube" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.sonarqube_instance_type # 8 GB: SonarQube + its search engine + PostgreSQL
  subnet_id              = aws_subnet.private["a"].id
  private_ip             = local.private_ips.sonarqube
  vpc_security_group_ids = [aws_security_group.main["sonarqube"].id]
  key_name               = aws_key_pair.main.key_name
  iam_instance_profile   = aws_iam_instance_profile.sonarqube.name

  user_data                   = local.sonarqube_user_data
  user_data_replace_on_change = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30 # database and search indexes
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name = "${var.project}-sonarqube"
    Role = "sonarqube"
  }

  lifecycle {
    ignore_changes = [ami]
  }
}
