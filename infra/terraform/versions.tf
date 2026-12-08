# -----------------------------------------------------------------------------
# Terraform + provider versions, and WHERE the state is stored.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10" # needed for S3 native locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Remote state in the bucket created by infra/bootstrap.
  # The backend is read before anything else, so it cannot use variables: values are written out.
  backend "s3" {
    bucket       = "bankapp-tfstate-712592479971-eu-north-1"
    key          = "bankapp/terraform.tfstate" # path of the state file inside the bucket
    region       = "eu-north-1"
    profile      = "default"
    encrypt      = true # encrypt the state object at rest
    use_lockfile = true # writes terraform.tfstate.tflock during a run: no two runs at once
  }
}
