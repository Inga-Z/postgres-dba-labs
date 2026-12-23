output "primary_endpoint" {
  value = aws_db_instance.primary.address
}

output "primary_az" {
  value = aws_db_instance.primary.availability_zone
}

output "replica_endpoint" {
  value = try(aws_db_instance.replica[0].address, null)
}

output "dr_endpoint" {
  value = try(aws_db_instance.dr_replica[0].address, null)
}

output "sg_id" {
  description = "Security group с доступом с твоего IP — для PITR-инстанса"
  value       = aws_security_group.pg.id
}
