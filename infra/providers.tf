terraform {
  # 1.10+ is required for S3-native state locking (use_lockfile), so no DynamoDB table is needed.
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 7.0"
    }
  }

  # Partial configuration. The values live in infra/backend.hcl, written by `make bootstrap`:
  #   terraform -chdir=infra init -backend-config=backend.hcl
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region

  # Every taggable resource gets these tags, so cost reports and the
  # destroy.sh leftover check can find everything this lab created.
  default_tags {
    tags = local.common_tags
  }
}

locals {
  common_tags = {
    Project   = var.project
    Owner     = var.owner
    TTL       = var.ttl
    ManagedBy = "terraform"
  }
}
