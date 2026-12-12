# -----------------------------------------------------------------------------
# BANKAPPGA-19: Jenkins server.
# Private subnet, no public IP. Sets itself up on first boot with no clicking:
# plugins from infra/jenkins/plugins.txt, settings from infra/jenkins/jenkins.yaml (JCasC),
# and an admin password it makes itself and saves in Secrets Manager.
# I reach the UI through an SSM tunnel for now; later through the load balancer.
# -----------------------------------------------------------------------------

# Empty secret. The server fills in the admin password on first boot,
# so the password is never in my code or in Terraform state.
resource "aws_secretsmanager_secret" "jenkins_admin" {
  name        = "${var.project}/jenkins/admin"
  description = "Jenkins admin login - made by the server on first boot"

  # Delete straight away on destroy, so tomorrow's apply can use the same name again
  recovery_window_in_days = 0
}

# --- IAM role --------------------------------------------------------------------

resource "aws_iam_role" "jenkins" {
  name               = "${var.project}-jenkins-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "jenkins_ssm" {
  role       = aws_iam_role.jenkins.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# The GitHub deploy key. I created this secret once by hand (not in Terraform), so it survives
# the nightly destroy and the key is never in Terraform state. Terraform only looks up its ARN.
data "aws_secretsmanager_secret" "github_deploy_key" {
  name = "${var.project}-github-deploy-key"
}

# NVD API key for OWASP Dependency-Check. Also created once by hand, outside Terraform.
data "aws_secretsmanager_secret" "nvd_api_key" {
  name = "${var.project}-nvd-api-key"
}

data "aws_iam_policy_document" "jenkins" {
  # Write its own admin password
  statement {
    actions   = ["secretsmanager:PutSecretValue"]
    resources = [aws_secretsmanager_secret.jenkins_admin.arn]
  }

  # The AWS Secrets Manager plugin lists secrets to find the ones tagged for Jenkins.
  # Listing shows names only, never values. AWS doesn't allow narrowing ListSecrets.
  statement {
    actions   = ["secretsmanager:ListSecrets"]
    resources = ["*"]
  }

  # Read only the secrets Jenkins actually uses
  statement {
    actions = ["secretsmanager:GetSecretValue"]
    resources = [
      aws_secretsmanager_secret.sonarqube_token.arn,
      aws_secretsmanager_secret.nexus_jenkins.arn,
      data.aws_secretsmanager_secret.github_deploy_key.arn,
      data.aws_secretsmanager_secret.nvd_api_key.arn,
    ]
  }

  # BANKAPPGA-45: deploy through the Ansible server with SSM Run Command (no SSH key, no open port).
  # Only the shell-script document, and only on the Ansible server itself.
  statement {
    actions = ["ssm:SendCommand"]
    resources = [
      aws_instance.ansible.arn,
      "arn:aws:ssm:${var.aws_region}::document/AWS-RunShellScript",
    ]
  }

  # Read the result of a command. AWS doesn't allow narrowing this one to certain commands.
  statement {
    actions   = ["ssm:GetCommandInvocation"]
    resources = ["*"]
  }

  # Find the Ansible server, and read/update the last healthy release of each environment
  statement {
    actions = ["ssm:GetParameter"]
    resources = concat(
      [aws_ssm_parameter.ansible_instance_id.arn],
      [for p in aws_ssm_parameter.last_good : p.arn],
    )
  }

  statement {
    actions   = ["ssm:PutParameter"]
    resources = [for p in aws_ssm_parameter.last_good : p.arn]
  }
}

resource "aws_iam_role_policy" "jenkins" {
  name   = "${var.project}-jenkins-policy"
  role   = aws_iam_role.jenkins.id
  policy = data.aws_iam_policy_document.jenkins.json
}

resource "aws_iam_instance_profile" "jenkins" {
  name = "${var.project}-jenkins-profile"
  role = aws_iam_role.jenkins.name
}

# --- First-boot setup (cloud-init) -------------------------------------------------
# yamlencode turns this into valid YAML, so I don't have to worry about indents or quotes.

locals {
  jenkins_files = "${path.module}/../jenkins"

  jenkins_user_data = join("\n", ["#cloud-config", yamlencode({
    hostname                  = "${var.project}-jenkins"
    preserve_hostname         = false
    prefer_fqdn_over_hostname = false

    # Jenkins' own package repository (the stable LTS releases).
    # Settings copied from Jenkins' official file: https://pkg.jenkins.io/rpm-stable/jenkins.repo
    yum_repos = {
      jenkins = {
        name          = "Jenkins LTS"
        baseurl       = "https://pkg.jenkins.io/rpm-stable"
        gpgkey        = "https://pkg.jenkins.io/rpm-stable/repodata/repomd.xml.key"
        gpgcheck      = true # check each package is signed by Jenkins
        repo_gpgcheck = true # check the package list itself is signed too
        enabled       = true
      }
    }

    packages = ["java-21-amazon-corretto-headless", "fontconfig", "jenkins", "docker", "git", "jq"]

    write_files = [
      { path = "/var/lib/jenkins/casc_configs/jenkins.yaml", content = file("${local.jenkins_files}/jenkins.yaml") },
      { path = "/var/lib/jenkins/plugins.txt", content = file("${local.jenkins_files}/plugins.txt") },
      # Docker may use the Nexus registry over plain HTTP (private network only, see README)
      { path = "/etc/docker/daemon.json", content = templatefile("${path.module}/../docker/daemon.json.tpl", { registry = local.nexus_registry }) },
      {
        path = "/etc/systemd/system/jenkins.service.d/override.conf"
        content = templatefile("${local.jenkins_files}/override.conf", {
          sonarqube_url  = "http://${local.private_ips.sonarqube}:9000"
          nexus_url      = "http://${local.private_ips.nexus}:8081"
          nexus_registry = local.nexus_registry
        })
      },
      {
        path        = "/usr/local/bin/jenkins-setup.sh"
        permissions = "0700"
        content = templatefile("${local.jenkins_files}/setup.sh", {
          region    = var.aws_region
          secret_id = aws_secretsmanager_secret.jenkins_admin.name
        })
      },
    ]

    runcmd = [["bash", "/usr/local/bin/jenkins-setup.sh"]]
  })])
}

# --- The server --------------------------------------------------------------------

resource "aws_instance" "jenkins" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.jenkins_instance_type # 4 GB memory: Jenkins needs it
  subnet_id              = aws_subnet.private["a"].id
  private_ip             = local.private_ips.jenkins # fixed, so SonarQube's webhook can find it
  vpc_security_group_ids = [aws_security_group.main["jenkins"].id]
  key_name               = aws_key_pair.main.key_name
  iam_instance_profile   = aws_iam_instance_profile.jenkins.name

  user_data                   = local.jenkins_user_data
  user_data_replace_on_change = true # changing the setup builds a fresh server

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 30 # builds, workspaces and Docker images need room
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name = "${var.project}-jenkins"
    Role = "jenkins"
  }

  lifecycle {
    ignore_changes = [ami]
  }
}
