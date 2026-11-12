variable "service_name" {
  description = "Microservice name owning this database."
  type        = string
}

variable "environment" {
  description = "Environment tier (staging or production)."
  type        = string
}

variable "vpc_id" {
  description = "Optional VPC ID. When empty, resolved dynamically by Environment=var.environment & NetworkTier=idp-fabric tags."
  type        = string
  default     = ""
}

variable "isolated_subnet_ids" {
  description = "Optional isolated DB subnet IDs. When empty, resolved dynamically by Tier=isolated-data tag."
  type        = list(string)
  default     = []
}

variable "allowed_cidr_blocks" {
  description = "Private Kubernetes node/pod CIDRs permitted to reach PostgreSQL port 5432."
  type        = list(string)
}

variable "instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t4g.medium"
}

variable "allocated_storage_gb" {
  description = "Allocated encrypted GP3 storage in GB."
  type        = number
  default     = 50
}

variable "deletion_protection" {
  description = "Enable RDS deletion protection (mandatory in production)."
  type        = bool
  default     = true
}

