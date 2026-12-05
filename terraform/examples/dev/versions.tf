terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0" # AWS_PROVIDER_VERSION in versions.env; the lock file holds its checksums
    }
  }

  # Remote state, one key per environment, with S3 native locking. `terraform init -backend=false` skips it: this
  # example is only validated and linted.
  backend "s3" {
    bucket       = "example-terraform-state"
    key          = "eks/dev.tfstate"
    region       = "eu-west-1"
    encrypt      = true
    use_lockfile = true
  }
}
