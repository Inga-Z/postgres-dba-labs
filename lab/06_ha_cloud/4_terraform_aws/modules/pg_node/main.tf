variable "name" { type = string }
variable "ami" { type = string }
variable "instance_type" { type = string }
variable "subnet_id" { type = string }
variable "security_group_id" { type = string }
variable "key_name" { type = string }

resource "aws_instance" "this" {
  ami                    = var.ami
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [var.security_group_id]
  key_name               = var.key_name

  root_block_device {
    volume_type = "gp3"
    volume_size = 20
    encrypted   = true
  }

  lifecycle {
    prevent_destroy = false      # Terraform откажется удалять или пересоздавать сервер
    ignore_changes  = [ami]     # не пересоздавать сервер, когда Ubuntu выпустит новый образ
  }

  tags = { Name = "pg-lab-${var.name}" }
}

output "public_ip" { value = aws_instance.this.public_ip }
output "private_ip" { value = aws_instance.this.private_ip }
output "az" { value = aws_instance.this.availability_zone }
