variable "name" {
  type = string
}

variable "subnet_ids" {
  description = "Private subnets (at least two AZs)"
  type        = list(string)
}

variable "security_group_id" {
  type = string
}

variable "engine_version" {
  type    = string
  default = "16.10"
}

variable "parameter_group_name" {
  type    = string
  default = "default.postgres16"
}

variable "instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "allocated_storage" {
  type    = number
  default = 20
}

variable "db_name" {
  type = string
}

variable "db_username" {
  type = string
}

variable "multi_az" {
  description = "true in prod (standby in a second AZ, about double the cost)"
  type        = bool
  default     = false
}

variable "availability_zone" {
  description = "Used only when multi_az is false"
  type        = string
  default     = null
}

variable "backup_retention_days" {
  type    = number
  default = 1
}

variable "deletion_protection" {
  description = "Change only while the DB is running (a stopped DB can't be modified)"
  type        = bool
  default     = false
}
