variable "name" {
  description = "Workload or environment identifier (e.g., idp-staging, idp-prod)."
  type        = string
}

variable "environment" {
  description = "Deployment environment tier."
  type        = string
  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be either 'staging' or 'production'."
  }
}

variable "vpc_cidr" {
  description = "Primary IPv4 CIDR block for the VPC (must not overlap across environments)."
  type        = string
  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid IPv4 CIDR block."
  }
}

variable "availability_zones" {
  description = "List of AWS Availability Zones to span."
  type        = list(string)
  validation {
    condition     = length(var.availability_zones) >= 2
    error_message = "At least 2 availability zones are required for high availability."
  }
}

variable "enable_flow_logs" {
  description = "Enable VPC Flow Logs for network forensics and anomaly auditing."
  type        = bool
  default     = true
}

variable "flow_logs_retention_days" {
  description = "CloudWatch Log Group retention for VPC Flow Logs."
  type        = number
  default     = 30
}

variable "cluster_name" {
  description = "Target EKS cluster name for Kubernetes ELB subnet auto-discovery tags."
  type        = string
}

