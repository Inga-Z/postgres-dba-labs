variable "region" {
  description = "Основной регион"
  type        = string
  default     = "eu-north-1"
}

variable "dr_region" {
  description = "Регион для DR-реплики"
  type        = string
  default     = "eu-west-1"
}

variable "my_ip_cidr" {
  description = "Твой внешний IP с маской /32 (curl -s https://checkip.amazonaws.com)"
  type        = string
}

variable "db_password" {
  description = "Пароль labadmin — только через export TF_VAR_db_password=..."
  type        = string
  sensitive   = true
}

variable "engine_version" {
  description = "Версия PostgreSQL в RDS"
  type        = string
  default     = "17"
}

variable "instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "multi_az" {
  description = "Standby в другой зоне доступности"
  type        = bool
  default     = true
}

variable "create_replica" {
  type    = bool
  default = false
}

variable "create_dr_replica" {
  type    = bool
  default = false
}
