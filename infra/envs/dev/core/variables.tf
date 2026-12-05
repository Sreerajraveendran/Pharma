variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "app_settings" {
  description = "Plain (non-secret) app settings stored in Parameter Store. Values in terraform.tfvars."
  type        = map(string)
}

variable "alert_email" {
  description = "Receives budget alerts. Value in terraform.tfvars."
  type        = string
}
