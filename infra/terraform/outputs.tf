# -----------------------------------------------------------------------------
# Values other parts of the stack needed after apply.
# -----------------------------------------------------------------------------

output "vpc_id" {
  description = "ID of the BankApp VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "IP range of the BankApp VPC"
  value       = aws_vpc.main.cidr_block
}
