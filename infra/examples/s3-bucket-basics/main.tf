# Phase 1 practice root (docs/TERRAFORM_GUIDE.md). One throwaway S3 bucket to learn the core loop:
# init -> fmt -> validate -> plan -> apply -> change -> plan -> destroy.
# State is LOCAL here (terraform.tfstate in this folder, gitignored) until the backend exercise.

terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Exercise 3: uncomment, then run `terraform init -migrate-state -backend-config=../base/backend.hcl`
  # backend "s3" {
  #   key = "sandbox/terraform.tfstate"
  # }
}

provider "aws" {
  region = var.region
}

variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "owner_note" {
  description = "Exercise 1: change this, then run plan and look for ~ (update in place)"
  type        = string
  default     = "day 1"
}

locals {
  tags = {
    Project = "pharmacore"
    Purpose = "terraform-sandbox"
    Note    = var.owner_note
  }
}

resource "aws_s3_bucket" "practice" {
  # bucket_prefix lets AWS add a unique suffix, so no name clashes
  bucket_prefix = "pharmacore-sandbox-"
  force_destroy = true # allows destroy even if objects were uploaded
  tags          = local.tags
}

resource "aws_s3_bucket_public_access_block" "practice" {
  # Reference -> Terraform creates the bucket first (dependency graph)
  bucket                  = aws_s3_bucket.practice.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "bucket_name" {
  value = aws_s3_bucket.practice.bucket
}
