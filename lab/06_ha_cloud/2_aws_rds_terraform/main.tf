# Лаба 2: PostgreSQL в Amazon RDS через Terraform.
# Primary (Multi-AZ) + read replica в том же регионе + DR-реплика в другом регионе.
# Пароль — только через переменную окружения TF_VAR_db_password, в файлы не писать.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.region
}

# Второй регион — для DR-реплики
provider "aws" {
  alias  = "dr"
  region = var.dr_region
}

data "aws_vpc" "default" {
  default = true
}

# DR-ресурсы создаются только с -var create_dr_replica=true:
# на Free plan второй регион закрыт политикой организации (SCP), иначе упал бы любой plan
data "aws_vpc" "dr_default" {
  count    = var.create_dr_replica ? 1 : 0
  provider = aws.dr
  default  = true
}

# Доступ к 5432 только с твоего IP
resource "aws_security_group" "pg" {
  name   = "pg-lab-pg"
  vpc_id = data.aws_vpc.default.id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "pg_dr" {
  count    = var.create_dr_replica ? 1 : 0
  provider = aws.dr
  name     = "pg-lab-pg-dr"
  vpc_id   = data.aws_vpc.dr_default[0].id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Параметры PostgreSQL в RDS — через parameter group, а не postgresql.conf
resource "aws_db_parameter_group" "pg" {
  name   = "pg-lab-pg17"
  family = "postgres17"

  parameter {
    name  = "log_min_duration_statement"
    value = "500"
  }
}

resource "aws_db_instance" "primary" {
  identifier              = "pg-lab-primary"
  engine                  = "postgres"
  engine_version          = var.engine_version
  instance_class          = var.instance_class
  allocated_storage       = 20
  storage_type            = "gp3"
  storage_encrypted       = true # ключ aws/rds; включить потом нельзя — только снапшот → восстановление
  db_name                 = "app"
  username                = "labadmin"
  password                = var.db_password
  multi_az                = var.multi_az
  backup_retention_period = 1 # > 0 нужен для реплик и PITR
  parameter_group_name    = aws_db_parameter_group.pg.name
  vpc_security_group_ids  = [aws_security_group.pg.id]
  publicly_accessible     = true
  skip_final_snapshot     = true
  deletion_protection     = false
  apply_immediately       = true
}

# Read replica в том же регионе — масштабирование чтения
resource "aws_db_instance" "replica" {
  count                  = var.create_replica ? 1 : 0
  identifier             = "pg-lab-replica"
  replicate_source_db    = aws_db_instance.primary.identifier
  instance_class         = var.instance_class
  vpc_security_group_ids = [aws_security_group.pg.id]
  publicly_accessible    = true
  skip_final_snapshot    = true
  apply_immediately      = true
}

# DR: реплика в другом регионе (источник указывается по ARN)
resource "aws_db_instance" "dr_replica" {
  count                  = var.create_dr_replica ? 1 : 0
  provider               = aws.dr
  identifier             = "pg-lab-dr"
  replicate_source_db    = aws_db_instance.primary.arn
  instance_class         = var.instance_class
  vpc_security_group_ids = [aws_security_group.pg_dr[0].id]
  publicly_accessible    = true
  skip_final_snapshot    = true
  apply_immediately      = true
}
