# -----------------------------------------------------------------------------
# BANKAPPGA-8: NAT gateway(s) with Elastic IPs.
# Lets servers in the PRIVATE subnets start connections OUT to the internet
# (OS updates, Docker Hub, Maven Central) while nothing on the internet can
# start a connection IN to them.
# -----------------------------------------------------------------------------

locals {
  # Which AZs get a NAT gateway: just the first ("a") or every AZ ("a", "b").
  nat_azs = var.single_nat_gateway ? [sort(keys(local.public_subnets))[0]] : sort(keys(local.public_subnets))
}

# A fixed public IP for each NAT gateway. Outside services (e.g. an allow-list)
# always see traffic from the VPC coming from this address.
resource "aws_eip" "nat" {
  for_each = toset(local.nat_azs)

  domain = "vpc"

  tags = {
    Name = "${var.project}-nat-eip-${each.key}"
  }

  depends_on = [aws_internet_gateway.main] # an EIP is only reachable once the VPC has an IGW
}

# The NAT gateway lives in a PUBLIC subnet: it reaches the internet through the IGW.
resource "aws_nat_gateway" "main" {
  for_each = toset(local.nat_azs)

  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id

  tags = {
    Name = "${var.project}-nat-${each.key}"
  }

  depends_on = [aws_internet_gateway.main]
}

# Default route for each private route table: everything outside the VPC -> NAT.
# Single mode: both tables use NAT "a". Per-AZ mode: table a -> NAT a, b -> NAT b.
resource "aws_route" "private_nat" {
  for_each = aws_route_table.private

  route_table_id         = each.value.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main[var.single_nat_gateway ? local.nat_azs[0] : each.key].id
}
