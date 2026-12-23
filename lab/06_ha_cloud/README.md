# High availability, backup and cloud labs

Overview and status — see the [main README](../../README.md#high-availability-backup-cloud--lab06_ha_cloud).

| Folder | Topic |
|---|---|
| [8_patroni](8_patroni/plan.md) | Patroni HA cluster in Docker: etcd ×3, 3 PostgreSQL nodes, HAProxy |
| [7_backup_pitr](7_backup_pitr/README.md) | pgBackRest: full / diff / incr, PITR, test restore, retention |
| [4_terraform_aws](4_terraform_aws/README.md) | Terraform on AWS: VPC, EC2 module, remote state, drift, import |
| [5_ansible_postgres](5_ansible_postgres/README.md) | Ansible: PostgreSQL 17 + 2 replicas on EC2, vault, rolling change (uses servers from lab 4) |
| [2_aws_rds_terraform](2_aws_rds_terraform/README.md) | RDS: Multi-AZ failover, read replica, PITR, drift |
| [1_k8s_zalando](1_k8s_zalando/README.md) | Zalando postgres-operator in minikube |
| [6_eks_zalando](6_eks_zalando/README.md) | Zalando postgres-operator on EKS |
| [3_citus](3_citus/README.md) | Sharding with Citus |

Rules used in every lab:
- passwords only through environment variables or Ansible Vault — never in files or journals;
- AWS: budget alert before starting, `terraform destroy` at the end and a check that nothing is left;
- `journal.md`: command → what I saw → conclusion.
