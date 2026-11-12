output "endpoint" {
  description = "Private RDS endpoint."
  value       = aws_db_instance.this.endpoint
}

output "address" {
  description = "Private RDS hostname."
  value       = aws_db_instance.this.address
}

output "port" {
  description = "PostgreSQL TCP port."
  value       = aws_db_instance.this.port
}

output "database_name" {
  description = "Provisioned database name."
  value       = aws_db_instance.this.db_name
}

output "username" {
  description = "Application service owner username."
  value       = aws_db_instance.this.username
}

output "password" {
  description = "Generated master password (stored in Kubernetes connection secret by Crossplane)."
  value       = random_password.master.result
  sensitive   = true
}

