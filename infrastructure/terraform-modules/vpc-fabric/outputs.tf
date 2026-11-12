output "vpc_id" {
  description = "Provisioned VPC ID."
  value       = aws_vpc.this.id
}

output "vpc_cidr" {
  description = "Primary VPC IPv4 CIDR block."
  value       = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  description = "Public edge subnet IDs."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "Private Kubernetes workload subnet IDs."
  value       = aws_subnet.private[*].id
}

output "isolated_db_subnet_ids" {
  description = "Isolated database subnet IDs with zero internet route."
  value       = aws_subnet.isolated_db[*].id
}

