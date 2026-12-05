variable "name" {
  type = string
}

variable "bucket_name" {
  description = "Globally unique S3 bucket name for the frontend files"
  type        = string
}

variable "s3_origin_id" {
  description = "CloudFront origin ID of the S3 origin (kept from the console-created distribution)"
  type        = string
}

variable "api_origin_id" {
  description = "CloudFront origin ID of the API origin; lab-control.yml looks it up by this ID"
  type        = string
  default     = "alb-api"
}

variable "oac_name" {
  description = "Origin Access Control name (kept from the console-created OAC)"
  type        = string
}

variable "origin_verify_parameter" {
  description = "SecureString holding the secret X-Origin-Verify header value"
  type        = string
}

variable "price_class" {
  type    = string
  default = "PriceClass_200"
}

variable "content_security_policy" {
  type    = string
  default = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self' data:; img-src 'self' data: blob: https:; connect-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'"
}
