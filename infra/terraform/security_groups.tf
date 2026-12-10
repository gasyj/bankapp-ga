# -----------------------------------------------------------------------------
# BANKAPPGA-9: security groups, the stateful firewall around every resource.
# Rule of the design: only the ALB (and the bastion, from your IP only) accept
# traffic from the internet. Everything else accepts traffic only FROM another
# security group, never from an IP range. Staging can never reach prod data.
# -----------------------------------------------------------------------------

locals {
  # One security group per role in the architecture diagram.
  security_groups = {
    alb       = "Application Load Balancer: HTTPS from the internet"
    bastion   = "Bastion host: SSH from the admin IP only"
    ansible   = "Ansible control node: SSH from bastion and Jenkins"
    jenkins   = "Jenkins: UI and webhooks via the ALB"
    sonarqube = "SonarQube: UI via the ALB, scans from Jenkins"
    nexus     = "Nexus: Maven and Docker registry"
    app-stage = "Staging Docker hosts"
    app-prod  = "Production Docker hosts"
    db-stage  = "Staging RDS MySQL"
    db-prod   = "Production RDS MySQL"
    lambda    = "Lambda that creates DB users"
  }

  # Ports in one place, so every rule uses the same numbers.
  ports = {
    ssh        = 22
    http       = 80
    https      = 443
    app        = 8080 # BankApp and Jenkins listen on 8080 (different hosts)
    app_health = 9090 # Spring Boot actuator health endpoint
    sonarqube  = 9000
    nexus      = 8081 # Nexus UI and Maven repositories
    registry   = 8082 # Nexus Docker registry connector
    mysql      = 3306
  }

  # Security-group-to-security-group rules: "<target> accepts <port> from <source>".
  # This table IS the network security design: review it like a firewall policy.
  sg_ingress = {
    ansible-ssh-from-bastion   = { sg = "ansible", port = local.ports.ssh, from = "bastion", desc = "Admin SSH via the bastion" }
    ansible-ssh-from-jenkins   = { sg = "ansible", port = local.ports.ssh, from = "jenkins", desc = "Jenkins triggers Ansible deploys" }
    jenkins-ui-from-alb        = { sg = "jenkins", port = local.ports.app, from = "alb", desc = "Jenkins UI and GitHub webhooks" }
    jenkins-ssh-from-ansible   = { sg = "jenkins", port = local.ports.ssh, from = "ansible", desc = "Ansible configures Jenkins" }
    jenkins-from-sonarqube     = { sg = "jenkins", port = local.ports.app, from = "sonarqube", desc = "SonarQube webhook: analysis finished" }
    sonarqube-ui-from-alb      = { sg = "sonarqube", port = local.ports.sonarqube, from = "alb", desc = "SonarQube UI" }
    sonarqube-from-jenkins     = { sg = "sonarqube", port = local.ports.sonarqube, from = "jenkins", desc = "Code analysis from the pipeline" }
    sonarqube-ssh-from-ansible = { sg = "sonarqube", port = local.ports.ssh, from = "ansible", desc = "Ansible configures SonarQube" }
    nexus-ui-from-alb          = { sg = "nexus", port = local.ports.nexus, from = "alb", desc = "Nexus UI" }
    nexus-maven-from-jenkins   = { sg = "nexus", port = local.ports.nexus, from = "jenkins", desc = "Maven artifacts from the pipeline" }
    nexus-push-from-jenkins    = { sg = "nexus", port = local.ports.registry, from = "jenkins", desc = "Docker image push from the pipeline" }
    nexus-pull-from-app-stage  = { sg = "nexus", port = local.ports.registry, from = "app-stage", desc = "Staging hosts pull images" }
    nexus-pull-from-app-prod   = { sg = "nexus", port = local.ports.registry, from = "app-prod", desc = "Prod hosts pull images" }
    nexus-ssh-from-ansible     = { sg = "nexus", port = local.ports.ssh, from = "ansible", desc = "Ansible configures Nexus" }
    app-stage-from-alb         = { sg = "app-stage", port = local.ports.app, from = "alb", desc = "Staging app traffic" }
    app-stage-health-from-alb  = { sg = "app-stage", port = local.ports.app_health, from = "alb", desc = "ALB health checks" }
    app-stage-ssh-from-ansible = { sg = "app-stage", port = local.ports.ssh, from = "ansible", desc = "Ansible deploys to staging" }
    app-prod-from-alb          = { sg = "app-prod", port = local.ports.app, from = "alb", desc = "Prod app traffic" }
    app-prod-health-from-alb   = { sg = "app-prod", port = local.ports.app_health, from = "alb", desc = "ALB health checks" }
    app-prod-ssh-from-ansible  = { sg = "app-prod", port = local.ports.ssh, from = "ansible", desc = "Ansible deploys to prod" }
    db-stage-from-app-stage    = { sg = "db-stage", port = local.ports.mysql, from = "app-stage", desc = "Staging app to staging DB only" }
    db-stage-from-lambda       = { sg = "db-stage", port = local.ports.mysql, from = "lambda", desc = "Lambda creates DB users" }
    db-prod-from-app-prod      = { sg = "db-prod", port = local.ports.mysql, from = "app-prod", desc = "Prod app to prod DB only" }
    db-prod-from-lambda        = { sg = "db-prod", port = local.ports.mysql, from = "lambda", desc = "Lambda creates DB users" }
  }

  # Groups whose servers may start connections out (updates, images, AWS APIs via NAT).
  # NOT here: alb (separate rule below) and the databases (no outbound at all).
  egress_all = ["bastion", "ansible", "jenkins", "sonarqube", "nexus", "app-stage", "app-prod", "lambda"]
}

resource "aws_security_group" "main" {
  for_each = local.security_groups

  name        = "${var.project}-${each.key}-sg"
  description = each.value
  vpc_id      = aws_vpc.main.id

  # Terraform removes AWS's default "allow all outbound" rule from groups it
  # creates, so a group with no egress rule below can start no connections.

  tags = {
    Name = "${var.project}-${each.key}-sg"
  }
}

# --- Rules from the internet: only the ALB, and SSH to the bastion -----------

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  security_group_id = aws_security_group.main["alb"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = local.ports.https
  to_port           = local.ports.https
  description       = "HTTPS from anywhere"
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.main["alb"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = local.ports.http
  to_port           = local.ports.http
  description       = "HTTP from anywhere, redirected to HTTPS by the ALB"
}

resource "aws_vpc_security_group_ingress_rule" "bastion_ssh" {
  security_group_id = aws_security_group.main["bastion"].id
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = local.ports.ssh
  to_port           = local.ports.ssh
  description       = "SSH from the admin IP only"
}

# --- Rules between groups (the table above) -----------------------------------

resource "aws_vpc_security_group_ingress_rule" "from_sg" {
  for_each = local.sg_ingress

  security_group_id            = aws_security_group.main[each.value.sg].id
  referenced_security_group_id = aws_security_group.main[each.value.from].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  description                  = each.value.desc
}

# --- Outbound rules -------------------------------------------------------------

# The ALB only talks to targets inside the VPC.
resource "aws_vpc_security_group_egress_rule" "alb_to_vpc" {
  security_group_id = aws_security_group.main["alb"].id
  cidr_ipv4         = var.vpc_cidr
  ip_protocol       = "-1"
  description       = "To targets inside the VPC only"
}

# Servers may start connections out. Inside the VPC the DESTINATION's ingress
# rules still decide; outside, traffic leaves through the NAT gateways.
resource "aws_vpc_security_group_egress_rule" "all" {
  for_each = toset(local.egress_all)

  security_group_id = aws_security_group.main[each.key].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Outbound (internet via NAT, AWS APIs, internal services)"
}
