# Bootstrap: the S3 bucket that holds every other stack's Terraform state.
# It can't store its own state in itself (chicken-and-egg), so this stack keeps LOCAL state.
# Run once per AWS account; the existing bucket was created by hand and can be adopted with:
#   terraform init
#   terraform apply -var state_bucket_name=<bucket>   (with the import blocks below uncommented)

terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "eu-north-1"
}

variable "state_bucket_name" {
  description = "Globally unique name, e.g. pharmacore-tfstate-<suffix>"
  type        = string
}

# import {
#   to = aws_s3_bucket.state
#   id = var.state_bucket_name
# }
# import {
#   to = aws_s3_bucket_versioning.state
#   id = var.state_bucket_name
# }
# import {
#   to = aws_s3_bucket_public_access_block.state
#   id = var.state_bucket_name
# }

resource "aws_s3_bucket" "state" {
  bucket = var.state_bucket_name

  lifecycle {
    prevent_destroy = true
  }
}

# Every state write keeps the old version, so a broken state can be restored
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "state_bucket" {
  value = aws_s3_bucket.state.bucket
}
