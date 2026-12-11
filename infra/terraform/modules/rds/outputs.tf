output "address" {
  description = "Hostname the app connects to (private)"
  value       = aws_db_instance.this.address
}

output "port" {
  value = aws_db_instance.this.port
}

output "secret_arn" {
  description = "Secrets Manager secret with the admin login (made and kept by AWS)"
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "identifier" {
  value = aws_db_instance.this.identifier
}

output "multi_az" {
  value = aws_db_instance.this.multi_az
}
