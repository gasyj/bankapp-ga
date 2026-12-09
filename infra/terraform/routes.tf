# -----------------------------------------------------------------------------
# BANKAPPGA-7: route tables. A route table is what makes a subnet public or private.
# Every route table automatically has a "local" route (172.16.0.0/16 -> local),
# so all subnets in the VPC can reach each other; security groups decide who may.
# -----------------------------------------------------------------------------

# --- Public: one table shared by both public subnets ------------------------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-public-rt"
  }
}

# Default route: anything not inside the VPC goes to the internet gateway.
# This one route is what makes the public subnets "public".
resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public # keys "a" and "b"

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# --- Private: one table per AZ ------------------------------------------------
# One per AZ so each AZ can send outbound traffic to its OWN NAT gateway
# (BANKAPPGA-8 adds that route). For now they only have the local route:
# private subnets cannot reach the internet at all.
resource "aws_route_table" "private" {
  for_each = local.private_subnets

  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-private-rt-${each.key}"
  }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[each.key].id # subnet a -> table a, b -> b
}
