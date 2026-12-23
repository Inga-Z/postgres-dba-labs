output "nodes" {
  value = { for k, m in module.node : k => { public_ip = m.public_ip, private_ip = m.private_ip, az = m.az } }
}
