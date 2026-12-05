variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  description = "At least two public subnets in different AZs"
  type        = list(string)
}

variable "security_group_id" {
  type = string
}

variable "target_instance_id" {
  description = "The app EC2; it must be running, or the attachment waits until it times out"
  type        = string
}

variable "origin_verify_value" {
  description = "Secret header value CloudFront sends"
  type        = string
  sensitive   = true
}

variable "deletion_protection" {
  description = "true in prod; false in dev so terraform destroy can remove it"
  type        = bool
  default     = false
}
