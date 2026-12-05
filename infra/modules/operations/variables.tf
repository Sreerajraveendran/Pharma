variable "name" {
  type = string
}

variable "account_id" {
  type = string
}

variable "ssm_prefix" {
  description = "Parameter Store path for the app settings, e.g. /pharmacore/prod"
  type        = string
}

variable "app_settings" {
  description = "Plain (non-secret) settings: NAME => value"
  type        = map(string)
}

variable "app_instance_id" {
  type = string
}

variable "app_instance_arn" {
  type = string
}

variable "nat_instance_id" {
  type = string
}

variable "nat_instance_arn" {
  type = string
}

variable "db_identifier" {
  type = string
}

variable "db_arn" {
  type = string
}

variable "stop_schedule" {
  description = "When the lab is stopped every night"
  type        = string
  default     = "cron(30 23 * * ? *)"
}

variable "stop_timezone" {
  type    = string
  default = "Asia/Calcutta"
}

variable "log_retention_days" {
  type    = number
  default = 7
}

variable "alert_email" {
  description = "Receives budget alerts"
  type        = string
}

variable "budget_name" {
  type = string
}

variable "budget_limit_usd" {
  type    = string
  default = "1.0"
}

variable "budget_alert_threshold_usd" {
  type    = number
  default = 0.01
}

variable "budget_start" {
  description = "Format YYYY-MM-DD_hh:mm"
  type        = string
}
