# Ubuntu 24.04 от Canonical
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_key_pair" "lab" {
  key_name   = "pg-lab"
  public_key = file(pathexpand(var.ssh_public_key_path))
}

# Свой модуль: один узел PostgreSQL = EC2 + диск
module "node" {
  source   = "./modules/pg_node"
  for_each = var.nodes

  name              = each.key
  ami               = data.aws_ami.ubuntu.id
  instance_type     = var.instance_type
  subnet_id         = aws_subnet.public[each.value].id
  security_group_id = aws_security_group.pg.id
  key_name          = aws_key_pair.lab.key_name
}

# Инвентарь для Ansible (лаба 5) — мост Terraform → Ansible
resource "local_file" "inventory" {
  filename = "${path.module}/../5_ansible_postgres/inventory/hosts.ini"
  content = templatefile("${path.module}/inventory.tftpl", {
    nodes = { for k, m in module.node : k => m }
  })
}
