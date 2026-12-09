# -----------------------------------------------------------------------------
# BANKAPPGA-11: bastion host, the single SSH entry point into the VPC.
# Public subnet a, public IP, SSH only from admin_cidr (bastion security group).
# From here you hop to private servers; nothing else is reachable from outside.
# -----------------------------------------------------------------------------

# Latest Amazon Linux 2023 AMI, published by AWS in a public SSM parameter.
# Never a hard-coded AMI ID: IDs differ per Region and go stale.
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# --- IAM: lets AWS Systems Manager reach the instance (Session Manager) -------
# A backup way in that needs no SSH and no open port, e.g. if your IP changes.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"] # only EC2 may use this role
    }
  }
}

resource "aws_iam_role" "bastion" {
  name               = "${var.project}-bastion-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "bastion_ssm" {
  role       = aws_iam_role.bastion.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" # SSM agent permissions only
}

resource "aws_iam_instance_profile" "bastion" {
  name = "${var.project}-bastion-profile"
  role = aws_iam_role.bastion.name
}

# --- The instance -------------------------------------------------------------

resource "aws_instance" "bastion" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.bastion_instance_type
  subnet_id              = aws_subnet.public["a"].id
  vpc_security_group_ids = [aws_security_group.main["bastion"].id]
  key_name               = aws_key_pair.main.key_name
  iam_instance_profile   = aws_iam_instance_profile.bastion.name

  # The subnet never hands out public IPs automatically; the bastion asks for one on purpose.
  associate_public_ip_address = true

  # First-boot settings (cloud-init): a readable hostname instead of ip-172-16-1-x,
  # so the prompt shows which server you are on.
  user_data = <<-EOF
    #cloud-config
    hostname: ${var.project}-bastion
    preserve_hostname: false
    # Amazon Linux prefers the EC2 DNS name (ip-172-16-x-x...) over our short
    # name unless told otherwise.
    prefer_fqdn_over_hostname: false
  EOF

  # user_data only runs on first boot, so a change replaces the instance.
  # Safe for the bastion: it holds no data.
  user_data_replace_on_change = true

  # IMDSv2 only: the instance metadata service (which hands out IAM credentials)
  # requires a session token. Blocks SSRF-style credential theft.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1 # tokens can't be forwarded to containers or other hops
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true # encrypted at rest with the AWS-managed EBS key
    delete_on_termination = true
  }

  tags = {
    Name = "${var.project}-bastion"
    Role = "bastion"
  }

  lifecycle {
    # AWS publishes a new AMI regularly. Without this, every new AMI would
    # make Terraform replace the bastion. Rebuilds pick up the latest anyway.
    ignore_changes = [ami]
  }
}