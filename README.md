# PostgreSQL DBA labs

Hands-on labs I use to practise PostgreSQL operations beyond my day-to-day work:
high availability, backup and point-in-time recovery, infrastructure as code on AWS,
and PostgreSQL internals.

Each lab folder has:
- `README.md` — the lab guide: task, requirements, checks (in Russian);
- code — Terraform, Ansible, Docker Compose, configs;
- `journal.md` — what I actually ran and observed, including mistakes (in Russian).

## Labs

### High availability, backup, cloud — [`lab/06_ha_cloud`](lab/06_ha_cloud/)

| Lab | Stack | Status | What I verified |
|---|---|---|---|
| [8. Patroni HA cluster in Docker](lab/06_ha_cloud/8_patroni/) | PostgreSQL 17, Patroni 4.1, etcd 3.6 ×3, HAProxy | **in progress** — steps 0–5 of 8, experiments 6.1–6.5 (switchover, failover, `pg_rewind`, `edit-config`, synchronous mode) | etcd quorum (writes fail with 1 of 3 nodes); 3-node Patroni cluster bootstrapped from one shared config, replicas created automatically via `pg_basebackup`; HAProxy routes writes to the leader and reads round-robin to replicas using Patroni REST health checks; planned switchover measured: ~4.9 s of write downtime, no data loss, plus a ~4 s HAProxy window where a write hit the demoted node (`rise`/`fall` asymmetry). failover measured: `docker stop` of the leader ~13.6 s of write downtime (Patroni ~1.4 s, the rest is HAProxy detecting the dead node), `docker kill` ~31.4 s (mostly waiting for the leader lease TTL to expire); the killed primary came back via crash recovery + `pg_rewind` in under a second, no data loss observed. Config changes via `edit-config`: a reload-level parameter applied on all three nodes within ~12 ms; a restart-level one (`shared_buffers`) only set Pending restart until `patronictl restart --pending`, which restarted nodes in list order (leader second, not last) — clients saw a ~2 s pause without errors and no failover. Checked precedence: a parameter in the local `patroni.yml` overrides the DCS value, except cluster-wide ones like `max_connections`, which are taken only from DCS. Synchronous mode: a graceful stop of the sync standby caused no write pause (it waits to be released by the leader), a kill of the last replica stalled COMMIT until the next leader loop (~2 s, up to `loop_wait`), and with `synchronous_mode_strict` COMMIT waited 47 s until a replica came back. Found and fixed a HAProxy issue: a restarted replica was marked UP in the write backend before its first health check (DNS re-resolve) and received an INSERT; `init-state fully-down` fixed it, at the cost of ~4 s without writes on a HAProxy restart. Next: split brain, loss of etcd quorum, rolling minor upgrade |
| [7. Backup and PITR](lab/06_ha_cloud/7_backup_pitr/) | pgBackRest, PostgreSQL 17 | parts 1–6 done; part 7 (S3 copy) not run | `pg_dump` vs physical backups; full / diff / incr and block-level incremental; PITR to a moment before `DROP TABLE` (new timeline); test restore to a separate directory; retention and its effect on PITR depth; PostgreSQL 17 built-in incremental backup + `pg_combinebackup` |
| [4. Terraform on AWS](lab/06_ha_cloud/4_terraform_aws/) | Terraform, AWS VPC / EC2 / S3 / KMS | done | VPC with subnets in several AZs, security group, EC2 nodes via a local module; remote state in S3 with locking; drift detection; `import` of a manually created bucket; full `destroy` and check that nothing is left |
| [5. Ansible: PostgreSQL + replicas](lab/06_ha_cloud/5_ansible_postgres/) | Ansible, PostgreSQL 17 on Ubuntu (EC2 from lab 4) | done | role installs PostgreSQL 17 from PGDG; 2 streaming replicas; passwords in Ansible Vault; idempotent second run (`changed=0`); variable precedence; rolling `work_mem` change with `serial: 1`; configuration drift caught with `--check --diff` |
| [2. AWS RDS](lab/06_ha_cloud/2_aws_rds_terraform/) | Terraform, RDS for PostgreSQL 17 | done (cross-region DR — theory only: second region blocked on the account) | Multi-AZ forced failover ≈ 17 s, same endpoint, DNS switch → app must reconnect; read replica; PITR to a new instance; parameter-group drift caught by `terraform plan`; DB password stored in plain text in `tfstate` |
| [1. Zalando operator in minikube](lab/06_ha_cloud/1_k8s_zalando/) | Kubernetes, Zalando postgres-operator | guide only, not run yet | — |
| [6. Zalando operator on EKS](lab/06_ha_cloud/6_eks_zalando/) | Terraform, EKS, Zalando | guide only, not run yet (`terraform validate` passes) | — |
| [3. Citus](lab/06_ha_cloud/3_citus/) | Citus, Docker Compose | guide only, not run yet | — |

### PostgreSQL internals and day-to-day DBA work

| Folder | What it covers |
|---|---|
| [`lab/02_practice`](lab/02_practice/) | Experiments with predictions first: MVCC (`xmin`/`xmax`, HOT), Read Committed vs Repeatable Read, row locks (`NOWAIT`, `SKIP LOCKED`), deadlocks, the xmin horizon blocking VACUUM, `work_mem` and sorts spilling to disk, freezing |
| [`lab/01_locks`](lab/01_locks/) | Runbook and a query for "who is blocking whom" |
| [`lab/03_live_coding`](lab/03_live_coding/) | SQL / DBA live-coding tasks with solutions |

## Local stand

Labs in `lab/01_locks`, `lab/02_practice` and `lab/03_live_coding` use one local PostgreSQL 17 container:

```bash
make up      # start
make psql    # connect
make down    # stop, keep data
make clean   # stop and delete data
```

The password `lab` in `docker-compose.yml` is for this local throw-away container only.

## How these labs were made

Lab guides were written with the help of an AI assistant. I ran the labs myself;
`journal.md` files are my own notes of what happened. In the Patroni lab I wrote all
manifests (`Dockerfile`, `docker-compose.yml`, `patroni.yml`, `haproxy.cfg`) myself,
using the assistant only for hints and review.

## Secrets

No passwords, Terraform state or plans, Ansible Vault files or `.env` files are stored here
(see [`.gitignore`](.gitignore)). Passwords are passed through environment variables
or Ansible Vault. Public IP addresses in journals are replaced with `<public-ip>`;
all AWS resources from these labs have been destroyed.
