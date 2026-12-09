# -----------------------------------------------------------------------------
# BANKAPPGA-4: the VPC, our private network in AWS.
# Subnets, internet gateway, route tables and NAT are added in later commits.
# -----------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block = var.vpc_cidr

  enable_dns_support   = true # instances can use the AWS DNS resolver
  enable_dns_hostnames = true # instances get DNS names; needed for RDS endpoints and SSM

  tags = {
    Name = "${var.project}-vpc"
  }
}

# Every VPC comes with a "default" security group that allows all traffic
# between its members. Taking it over with no rules means nothing can use it
# by accident (CIS AWS Foundations Benchmark control).
resource "aws_default_security_group" "main" {
  vpc_id = aws_vpc.main.id

  # no ingress or egress blocks = all rules removed

  tags = {
    Name = "${var.project}-default-sg-locked"
  }
}
