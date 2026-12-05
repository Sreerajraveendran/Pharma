variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "account_id" {
  type = string
}

variable "subnet_id" {
  description = "Private subnet for the instance"
  type        = string
}

variable "security_group_id" {
  type = string
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "architecture" {
  description = "x86_64 for t3, arm64 for t4g"
  type        = string
  default     = "x86_64"
}

variable "root_volume_size" {
  type    = number
  default = 8
}

variable "user_data" {
  description = "First-boot script (deploy/user-data.sh)"
  type        = string
}

variable "ssm_prefix" {
  description = "Parameter Store path the app reads its settings from, e.g. /pharmacore/prod"
  type        = string
}
