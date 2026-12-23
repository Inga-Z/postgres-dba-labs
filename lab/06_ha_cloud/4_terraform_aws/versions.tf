terraform {
  required_version = ">= 1.10"
  required_providers {
    aws   = { source = "hashicorp/aws", version = ">= 5.0" }
    local = { source = "hashicorp/local", version = ">= 2.0" }
  }
  # Remote state в S3 с блокировкой через lock-файл в бакете (Terraform 1.10+).
  # Имя бакета передаётся при init: terraform init -backend-config="bucket=<из state_bucket>"
  backend "s3" {
    key          = "pg-lab/base.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "pg-lab" }
  }
}
