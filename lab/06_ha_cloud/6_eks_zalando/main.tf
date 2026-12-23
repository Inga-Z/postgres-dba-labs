# Лаба 6: EKS в режиме Auto Mode (AWS сам управляет узлами и EBS-дисками) для оператора Zalando.
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 6.0" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "pg-lab-eks" }
  }
}

variable "region" {
  type    = string
  default = "eu-north-1"
}

# Брать версию в стандартной поддержке: в extended support EKS стоит в 6 раз дороже
variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name = "pg-lab"
  azs  = slice(data.aws_availability_zones.available.names, 0, 3)
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name            = local.name
  cidr            = "10.30.0.0/16"
  azs             = local.azs
  private_subnets = ["10.30.1.0/24", "10.30.2.0/24", "10.30.3.0/24"]
  public_subnets  = ["10.30.101.0/24", "10.30.102.0/24", "10.30.103.0/24"]

  enable_nat_gateway = true
  single_nat_gateway = true # дешевле; в проде — по NAT на зону

  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }
  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = local.name
  kubernetes_version = var.kubernetes_version

  endpoint_public_access                   = true
  enable_cluster_creator_admin_permissions = true

  # Auto Mode: узлы, автоскейлинг, EBS CSI и балансировщики — на стороне AWS
  compute_config = {
    enabled    = true
    node_pools = ["general-purpose"]
  }

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets
}

output "cluster_name" {
  value = module.eks.cluster_name
}

output "configure_kubectl" {
  value = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}
