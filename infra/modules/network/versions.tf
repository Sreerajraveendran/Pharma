# Modules declare which Terraform and provider versions they work with, but no provider
# configuration or backend: those come from the environment that calls them (envs/...).
terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}
