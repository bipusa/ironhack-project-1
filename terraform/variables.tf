# DONE FOR YOU: the region. verify-teardown.sh reads it from here, so set it only here.
# Add your own variables below (for example, the address that may SSH in).
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string

}

variable "my_ip" {
  description = "My public IP address to SSH into the bastion host"
  type        = string

  validation {
    condition = can(cidrnetmask(var.my_ip)) && can(regex("/32$", var.my_ip))

    error_message = "my_ip must be a valid IPv4 CIDR ending in /32."
  }
}

variable "web_instance_type" {
  description = "Instance type for Python Vote and Node.js Result"
  type        = string

}

variable "worker_instance_type" {
  description = "Instance type for the .NET worker and compilation"
  type        = string

}

variable "data_instance_type" {
  description = "Instance type for Redis and PostgreSQL"
  type        = string

}