# -----------------------------------------------------------------------------
# BANKAPPGA-6: the internet gateway, the VPC's door to the internet.
# On its own it does nothing: traffic only uses it once a route table points
# to it (BANKAPPGA-7). Only the public subnets will get that route.
# -----------------------------------------------------------------------------

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id # attaches it to our VPC (one IGW per VPC)

  tags = {
    Name = "${var.project}-igw"
  }
}
