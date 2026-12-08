# -----------------------------------------------------------------------------
# BANKAPPGA-5: 2 public + 2 private subnets, one of each per Availability Zone.
# Public  = will get a route to the internet gateway (ALB, NAT gateways).
# Private = no direct internet route (Jenkins, tools, app servers, databases).
# -----------------------------------------------------------------------------

locals {
  # Turn the lists into maps keyed by the AZ letter ("a", "b"), e.g.
  # { a = { az = "eu-north-1a", cidr = "172.16.1.0/24" }, b = { ... } }
  # for_each over a map gives stable addresses: aws_subnet.public["a"].
  public_subnets = {
    for i, az in var.azs : substr(az, -1, 1) => { az = az, cidr = var.public_subnet_cidrs[i] }
  }
  private_subnets = {
    for i, az in var.azs : substr(az, -1, 1) => { az = az, cidr = var.private_subnet_cidrs[i] }
  }
}

resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  # Nothing gets a public IP just by being launched here: the ALB and NAT
  # gateways manage their own addresses. Public IPs are opt-in, never automatic.
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project}-public-subnet-${each.key}"
    Tier = "public"
  }
}

resource "aws_subnet" "private" {
  for_each = local.private_subnets

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az

  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project}-private-subnet-${each.key}"
    Tier = "private"
  }
}
