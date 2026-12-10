terraform {
  required_version = ">= 1.15, <= 1.17.3"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 6.75.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "= 2.8.1"
    }
    local = {
      source  = "hashicorp/local"
      version = "= 2.9.1"
    }
    template = {
      source  = "hashicorp/template"
      version = "= 2.2.0"
    }
    git = {
      source  = "metio/git"
      version = "= 2026.11.28"
    }
    time = {
      source = "hashicorp/time"
      version = "= 0.14.2"
    }
  }
  backend "s3" {
    # Variables can not be used here
    region = "us-east-1"
    key    = "portal2/terraform/terraform.tfstate"
  }
}

provider "aws" {
  region = "us-east-1"
  default_tags {
    tags = local.default_tags
  }
}
