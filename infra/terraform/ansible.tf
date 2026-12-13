# -----------------------------------------------------------------------------
# BANKAPPGA-12: Ansible server.
# It sits in a private subnet with no public IP. I reach it through the bastion.
# Jenkins will ask it to deploy the app to the Docker hosts.
# -----------------------------------------------------------------------------

# --- IAM role ------------------------------------------------------------------

resource "aws_iam_role" "ansible" {
  name               = "${var.project}-ansible-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json # same "only EC2" trust as the bastion
}

# So I can log in with SSM, same as the bastion
resource "aws_iam_role_policy_attachment" "ansible_ssm" {
  role       = aws_iam_role.ansible.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Where the Ansible server puts its PUBLIC key, so the Docker hosts can trust it.
# Terraform makes it with a placeholder; the server fills in the real key on first boot.
resource "aws_ssm_parameter" "ansible_public_key" {
  name  = "/${var.project}/ansible/public-key"
  type  = "String" # a public key isn't secret, so no encryption needed
  value = "pending"

  lifecycle {
    ignore_changes = [value] # the server changes it, so Terraform shouldn't put it back
  }
}

# What the Ansible server is allowed to do (on top of SSM)
data "aws_iam_policy_document" "ansible" {
  # Look up the Docker hosts by their tags (dynamic inventory). Read-only.
  statement {
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"] # AWS doesn't allow narrowing Describe calls to certain servers
  }

  # Save its own public key, and only into this one parameter
  statement {
    actions   = ["ssm:PutParameter"]
    resources = [aws_ssm_parameter.ansible_public_key.arn]
  }
}

resource "aws_iam_role_policy" "ansible" {
  name   = "${var.project}-ansible-policy"
  role   = aws_iam_role.ansible.id
  policy = data.aws_iam_policy_document.ansible.json
}

resource "aws_iam_instance_profile" "ansible" {
  name = "${var.project}-ansible-profile"
  role = aws_iam_role.ansible.name
}

# --- The server ------------------------------------------------------------------

resource "aws_instance" "ansible" {
  ami                    = data.aws_ssm_parameter.al2023.value # same image lookup as the bastion
  instance_type          = var.ansible_instance_type
  subnet_id              = aws_subnet.private["a"].id # private: no way in from the internet
  vpc_security_group_ids = [aws_security_group.main["ansible"].id]
  key_name               = aws_key_pair.main.key_name
  iam_instance_profile   = aws_iam_instance_profile.ansible.name

  # First boot:
  # 1. set the name
  # 2. make the server's own SSH key and save the PUBLIC half in SSM for the Docker hosts.
  #    The private key never leaves this server and is never in Terraform state.
  # 3. install Ansible in its own Python 3.11 folder (a venv) so it doesn't clash with the system Python
  user_data = <<-EOF
    #cloud-config
    hostname: ${var.project}-ansible
    preserve_hostname: false
    prefer_fqdn_over_hostname: false
    packages:
      - python3.11
      - python3.11-pip
      - git
    runcmd:
      - su - ec2-user -c 'ssh-keygen -q -t ed25519 -N "" -f ~/.ssh/id_ed25519 -C ${var.project}-ansible'
      - aws ssm put-parameter --region ${var.aws_region} --name ${aws_ssm_parameter.ansible_public_key.name} --type String --overwrite --value "$(cat /home/ec2-user/.ssh/id_ed25519.pub)"
      - python3.11 -m venv /opt/ansible
      - /opt/ansible/bin/pip install --quiet "ansible-core==2.17.*" "boto3==1.*"
      - ln -sf /opt/ansible/bin/ansible* /usr/local/bin/
      - su - ec2-user -c '/opt/ansible/bin/ansible-galaxy collection install "amazon.aws:>=9.0.0,<10.0.0"'
  EOF

  # A change to user_data builds a new server. Fine: nothing is stored on it yet.
  user_data_replace_on_change = true

  # IMDSv2 only, same as the bastion
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name = "${var.project}-ansible"
    Role = "ansible"
  }

  lifecycle {
    ignore_changes = [ami] # don't rebuild every time AWS releases a new image
  }
}

# BANKAPPGA-45: lets Jenkins find the Ansible server to send deploy commands to it.
resource "aws_ssm_parameter" "ansible_instance_id" {
  name  = "/${var.project}/ansible/instance-id"
  type  = "String"
  value = aws_instance.ansible.id
}

# The last release that passed verification in each environment. Jenkins updates it after
# each successful deploy. Terraform only creates it ("none"), then leaves the value alone.
resource "aws_ssm_parameter" "last_good" {
  for_each = local.app_envs

  name  = "/${var.project}/${each.key}/last-good"
  type  = "String"
  value = "none"

  lifecycle {
    ignore_changes = [value] # Jenkins owns the value after creation
  }
}
