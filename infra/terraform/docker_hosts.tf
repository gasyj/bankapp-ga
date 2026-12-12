# -----------------------------------------------------------------------------
# BANKAPPGA-16: Docker hosts that run the BankApp containers.
# One Auto Scaling group per environment, in the private subnets:
#   stage = 1 host, prod = 2 hosts (one per AZ, so prod survives an AZ failure)
# If a host dies, the Auto Scaling group replaces it on its own.
# -----------------------------------------------------------------------------

locals {
  app_envs = var.app_host_count # { stage = 1, prod = 2 }
}

# --- IAM: a separate role per environment ----------------------------------------
# Separate roles so that later, staging can never read prod's secrets.

resource "aws_iam_role" "app" {
  for_each = local.app_envs

  name               = "${var.project}-app-${each.key}-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "app_ssm" {
  for_each = local.app_envs

  role       = aws_iam_role.app[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# What a Docker host may read: the Ansible server's public key, the Nexus pull-only login,
# and its OWN environment's database details. One policy per environment,
# so a stage host can never read prod's database address, ARN or password.
data "aws_iam_policy_document" "app" {
  for_each = local.app_envs

  statement {
    actions = ["ssm:GetParameter"]
    resources = [
      aws_ssm_parameter.ansible_public_key.arn,
      aws_ssm_parameter.db_endpoint[each.key].arn,   # this environment's DB address only
      aws_ssm_parameter.db_secret_arn[each.key].arn, # and its secret's ARN
    ]
  }

  statement {
    actions = ["secretsmanager:GetSecretValue"]
    resources = [
      aws_secretsmanager_secret.nexus_puller.arn,
      module.db[each.key].secret_arn, # this environment's DB login only
    ]
  }
}

resource "aws_iam_role_policy" "app" {
  for_each = local.app_envs

  name   = "${var.project}-app-${each.key}-policy"
  role   = aws_iam_role.app[each.key].id
  policy = data.aws_iam_policy_document.app[each.key].json
}

resource "aws_iam_instance_profile" "app" {
  for_each = local.app_envs

  name = "${var.project}-app-${each.key}-profile"
  role = aws_iam_role.app[each.key].name
}

# --- Launch template: the "recipe" for every Docker host ----------------------------

resource "aws_launch_template" "app" {
  for_each = local.app_envs

  name                   = "${var.project}-app-${each.key}"
  image_id               = data.aws_ssm_parameter.al2023.value
  instance_type          = var.app_instance_type
  key_name               = aws_key_pair.main.key_name
  vpc_security_group_ids = [aws_security_group.main["app-${each.key}"].id] # stage and prod have different firewalls
  update_default_version = true

  iam_instance_profile {
    name = aws_iam_instance_profile.app[each.key].name
  }

  # IMDSv2 only. Hop limit 1 also stops containers reaching the metadata service.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type           = "gp3"
      volume_size           = 10 # a bit more than the others: room for Docker images
      encrypted             = true
      delete_on_termination = true
    }
  }

  # First boot:
  # 1. a name like bankapp-app-prod-1a2b (end of the instance ID), so each host is different
  # 2. install Docker and start it
  # 3. trust the Ansible server's key (waits for it if Ansible isn't ready yet)
  user_data = base64encode(<<-EOF
    #cloud-config
    preserve_hostname: true
    write_files:
      - path: /etc/docker/daemon.json
        content: |
          ${indent(6, templatefile("${path.module}/../docker/daemon.json.tpl", { registry = local.nexus_registry }))}
    packages:
      - docker
    runcmd:
      - hostnamectl set-hostname "${var.project}-app-${each.key}-$(cloud-init query instance_id | tail -c 5)"
      - systemctl enable --now docker
      - usermod -aG docker ec2-user
      - |
        for i in $(seq 1 30); do
          KEY=$(aws ssm get-parameter --region ${var.aws_region} --name ${aws_ssm_parameter.ansible_public_key.name} --query Parameter.Value --output text)
          case "$KEY" in ssh-*) echo "$KEY" >> /home/ec2-user/.ssh/authorized_keys; break ;; esac
          sleep 10
        done
  EOF
  )

  # Tags for the servers. The Ansible inventory finds hosts by Role and Env.
  tag_specifications {
    resource_type = "instance"
    tags = {
      Name      = "${var.project}-app-${each.key}"
      Project   = var.project
      ManagedBy = "terraform"
      Role      = "app"
      Env       = each.key
    }
  }

  tag_specifications {
    resource_type = "volume"
    tags = {
      Name    = "${var.project}-app-${each.key}-disk"
      Project = var.project
    }
  }
}

# --- Auto Scaling group: keeps the right number of hosts running ---------------------

resource "aws_autoscaling_group" "app" {
  for_each = local.app_envs

  name                = "${var.project}-app-${each.key}"
  min_size            = each.value
  max_size            = each.value + 1 # one spare slot so a rolling update can add before removing
  desired_capacity    = each.value
  vpc_zone_identifier = [for s in aws_subnet.private : s.id] # spread across both private subnets
  health_check_type   = "EC2"                                # will change to "ELB" once the load balancer exists

  launch_template {
    id      = aws_launch_template.app[each.key].id
    version = aws_launch_template.app[each.key].latest_version
  }

  # When the recipe changes, replace hosts a few at a time instead of all at once
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.project}-app-${each.key}"
    propagate_at_launch = false # the launch template already tags the servers
  }
}
