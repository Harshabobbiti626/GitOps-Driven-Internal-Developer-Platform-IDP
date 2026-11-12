data "aws_vpc" "fabric" {
  count = var.vpc_id == "" ? 1 : 0
  tags = {
    Environment = var.environment
    NetworkTier = "idp-fabric"
  }
}

data "aws_subnets" "isolated_db" {
  count = length(var.isolated_subnet_ids) == 0 ? 1 : 0
  filter {
    name   = "vpc-id"
    values = [local.resolved_vpc_id]
  }
  tags = {
    Tier = "isolated-data"
  }
}

locals {
  identifier              = "${var.service_name}-${var.environment}-pg"
  resolved_vpc_id         = var.vpc_id != "" ? var.vpc_id : data.aws_vpc.fabric[0].id
  resolved_db_subnet_ids  = length(var.isolated_subnet_ids) > 0 ? var.isolated_subnet_ids : data.aws_subnets.isolated_db[0].ids
  common_tags = {
    ManagedBy   = "Crossplane-Terraform"
    Service     = var.service_name
    Environment = var.environment
  }
}

resource "random_password" "master" {
  length  = 28
  special = false
}

resource "aws_db_subnet_group" "this" {
  name       = "${local.identifier}-subnets"
  subnet_ids = local.resolved_db_subnet_ids
  tags       = local.common_tags
}

resource "aws_security_group" "this" {
  name        = "${local.identifier}-sg"
  description = "Strict private PostgreSQL access from workload CIDRs only"
  vpc_id      = local.resolved_vpc_id

  ingress {
    description = "PostgreSQL TLS from workload subnets"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  tags = local.common_tags
}

resource "aws_db_parameter_group" "tls" {
  name   = "${local.identifier}-params"
  family = "postgres16"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  tags = local.common_tags
}

resource "aws_db_instance" "this" {
  identifier                  = local.identifier
  engine                      = "postgres"
  engine_version              = "16.3"
  instance_class              = var.instance_class
  allocated_storage           = var.allocated_storage_gb
  storage_type                = "gp3"
  storage_encrypted           = true
  db_name                     = replace(var.service_name, "-", "_")
  username                    = "svc_owner"
  password                    = random_password.master.result
  db_subnet_group_name        = aws_db_subnet_group.this.name
  vpc_security_group_ids      = [aws_security_group.this.id]
  parameter_group_name        = aws_db_parameter_group.tls.name
  publicly_accessible         = false
  multi_az                    = var.environment == "production"
  deletion_protection         = var.deletion_protection
  skip_final_snapshot         = var.environment != "production"
  backup_retention_period     = var.environment == "production" ? 14 : 3
  auto_minor_version_upgrade  = true

  tags = local.common_tags
}

