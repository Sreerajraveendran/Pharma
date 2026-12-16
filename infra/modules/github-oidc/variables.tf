variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "github_subjects" {
  description = "OIDC 'sub' patterns allowed to assume the role, e.g. repo:<owner>/<repo>:ref:refs/heads/main"
  type        = list(string)
}

variable "policy_name" {
  description = "Inline policy name (the existing one is 'delpoy'; renaming recreates the policy)"
  type        = string
  default     = "deploy"
}

variable "frontend_bucket_arn" {
  type = string
}

variable "distribution_arn" {
  type = string
}

variable "ecr_repository_arn" {
  type = string
}

variable "lab_instance_arns" {
  description = "Instances the workflows may start and stop (app first, then NAT)"
  type        = list(string)
}

variable "app_instance_arn" {
  description = "Instance the deploy workflow may run commands on"
  type        = string
}

variable "db_arn" {
  type = string
}

variable "ansible_bucket_arn" {
  description = "Scratch bucket the Ansible SSM connection moves files through"
  type        = string
}
