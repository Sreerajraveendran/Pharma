variable "name" {
  description = "Name prefix for every resource"
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "private_subnets" {
  description = "Short name (used in the Name tag) => AZ and CIDR"
  type = map(object({
    availability_zone = string
    cidr              = string
  }))
}

variable "public_subnet_id" {
  description = "Public subnet (with an Internet Gateway route) for the NAT instance"
  type        = string
}

variable "nat_security_group_id" {
  type = string
}

variable "nat_instance_type" {
  type    = string
  default = "t4g.micro"
}

variable "nat_architecture" {
  description = "arm64 for Graviton types (t4g), x86_64 for t3"
  type        = string
  default     = "arm64"
}
