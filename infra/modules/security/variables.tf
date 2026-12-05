variable "name" {
  description = "Name prefix for every resource, e.g. pharmacore"
  type        = string
}

variable "vpc_id" {
  description = "VPC the security groups belong to"
  type        = string
}
