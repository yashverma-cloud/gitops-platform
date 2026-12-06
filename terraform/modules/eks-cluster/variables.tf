variable "name" {
  description = "Cluster name. Also names the IAM roles, the KMS alias and the log group."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,37}[a-z0-9]$", var.name))
    error_message = "Use 3 to 39 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes version of the control plane and the nodes. Keep it in EKS standard support."
  type        = string
  default     = "1.35"
}

variable "subnet_ids" {
  description = "Private subnets in at least two Availability Zones, for the control plane's network interfaces and the nodes."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "EKS needs subnets in at least two Availability Zones."
  }
}

variable "endpoint_public_access" {
  description = "Expose the Kubernetes API on a public endpoint. Off by default: reach it from inside the VPC (VPN, bastion or a CI runner there)."
  type        = bool
  default     = false
}

variable "public_access_cidrs" {
  description = "Networks allowed to reach the public endpoint, when it is on."
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.public_access_cidrs, "0.0.0.0/0")
    error_message = "Name the networks that may reach the API; 0.0.0.0/0 opens it to the whole internet."
  }

  # EKS reads an empty list as 0.0.0.0/0, so a public endpoint must name its networks.
  validation {
    condition     = !var.endpoint_public_access || length(var.public_access_cidrs) > 0
    error_message = "With endpoint_public_access on, list the networks that may reach the API; an empty list means the whole internet."
  }
}

variable "admin_principal_arns" {
  description = "IAM roles or users given cluster admin through EKS access entries."
  type        = list(string)
  default     = []
}

variable "node_instance_types" {
  description = "Instance types for the managed node group."
  type        = list(string)
  default     = ["m7i.large"]
}

variable "node_count" {
  description = "Size of the managed node group. An autoscaler may change the desired count; Terraform leaves it alone after creation."
  type = object({
    min     = number
    desired = number
    max     = number
  })
  default = { min = 2, desired = 2, max = 4 }

  validation {
    condition     = var.node_count.min <= var.node_count.desired && var.node_count.desired <= var.node_count.max
    error_message = "Expected min <= desired <= max."
  }
}

variable "log_retention_days" {
  description = "How long CloudWatch keeps the control plane logs."
  type        = number
  default     = 365
}

variable "tags" {
  description = "Tags for every resource the module creates."
  type        = map(string)
  default     = {}
}
