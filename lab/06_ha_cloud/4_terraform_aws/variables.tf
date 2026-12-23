variable "region" {
  type    = string
  default = "eu-north-1"
}

variable "my_ip_cidr" {
  description = "Твой IP /32: export TF_VAR_my_ip_cidr=\"$(curl -s https://checkip.amazonaws.com)/32\""
  type        = string
}

variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/aws_lab.pub"
}

variable "instance_type" {
  type    = string
  default = "t3.small"
}

# Узел → номер подсети (зоны доступности)
variable "nodes" {
  type    = map(number)
  default = { pg1 = 0, pg2 = 1, pg3 = 2 }
}
