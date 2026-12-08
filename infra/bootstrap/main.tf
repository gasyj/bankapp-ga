# -----------------------------------------------------------------------------
# Bootstrap: the S3 bucket that stores Terraform state for the main stack.
# Applied ONCE, keeps its own state locally (git-ignored), never destroyed nightly.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.10" # 1.10+ is needed for S3 native state locking

  required_providers {
    aws = {
      source  = "hashicorp/aws" # where Terraform downloads the AWS plugin from
      version = "~> 6.0"        # any 6.x, never 7.0: avoids surprise breaking changes
    }
  }
}

provider "aws" {
  region  = "eu-north-1" # your account only allows this Region
  profile = "default"    # the AWS CLI profile to use

  default_tags { # added to EVERY resource automatically
    tags = {
      Project   = "bankapp"
      ManagedBy = "terraform"
      Component = "tfstate-bootstrap"
    }
  }
}

# --- Who am I? Reads the account ID so it is never typed by hand ------------
data "aws_caller_identity" "current" {}

locals {
  # Bucket names are global across ALL AWS accounts: account ID + Region make it unique.
  state_bucket_name = "bankapp-tfstate-${data.aws_caller_identity.current.account_id}-eu-north-1"
}

# --- 1. The bucket itself ---------------------------------------------------
resource "aws_s3_bucket" "tfstate" {
  bucket = local.state_bucket_name

  lifecycle {
    prevent_destroy = true # any plan that would delete this bucket fails
  }
}

# --- 2. Versioning: every change to the state file is kept ------------------
resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  versioning_configuration {
    status = "Enabled"
  }
}

# --- 3. Encryption at rest --------------------------------------------------
resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3: AWS-managed keys, no extra cost
    }
  }
}

# --- 4. Block every form of public access -----------------------------------
resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  block_public_acls       = true # reject requests that add public ACLs
  ignore_public_acls      = true # ignore any public ACLs that already exist
  block_public_policy     = true # reject bucket policies that grant public access
  restrict_public_buckets = true # if a public policy slips in, only AWS principals can use it
}

# --- 5. Keep old state versions for 90 days, then clean up ------------------
resource "aws_s3_bucket_lifecycle_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {} # applies to every object in the bucket

    noncurrent_version_expiration {
      noncurrent_days = 90 # old versions deleted 90 days after being replaced
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7 # tidy up failed large uploads
    }
  }

  depends_on = [aws_s3_bucket_versioning.tfstate] # versioning must exist first
}

# --- 6. Policy document: refuse any request that is not HTTPS ---------------
data "aws_iam_policy_document" "tfstate_tls_only" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    principals {
      type        = "*"
      identifiers = ["*"] # applies to everyone, including you
    }

    resources = [
      aws_s3_bucket.tfstate.arn,        # the bucket itself (list, settings)
      "${aws_s3_bucket.tfstate.arn}/*", # every object inside it (the state files)
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"] # i.e. the request came over plain HTTP
    }
  }
}

# --- 7. Attach the policy to the bucket -------------------------------------
resource "aws_s3_bucket_policy" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  policy = data.aws_iam_policy_document.tfstate_tls_only.json

  # S3 rejects overlapping changes on one bucket: apply the public access block first.
  depends_on = [aws_s3_bucket_public_access_block.tfstate]
}

# --- Outputs: values printed after apply ------------------------------------
output "bucket_name" {
  description = "Name of the Terraform state bucket"
  value       = aws_s3_bucket.tfstate.bucket
}

output "bucket_arn" {
  description = "ARN of the Terraform state bucket (for IAM policies)"
  value       = aws_s3_bucket.tfstate.arn
}
