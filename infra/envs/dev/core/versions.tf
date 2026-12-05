terraform {
  required_version = ">= 1.11"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bucket name in backend.hcl (gitignored):  terraform init -backend-config=backend.hcl
  backend "s3" {
    key          = "dev/core/terraform.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}
