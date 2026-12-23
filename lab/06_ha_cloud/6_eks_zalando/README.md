# Лаба 6. Kubernetes в AWS: EKS + оператор Zalando, 3 зоны доступности (≈3 ч)

Закрывает: Kubernetes в облаке, оператор Zalando на «настоящем» кластере, отказ узла и зоны, PodDisruptionBudget, диски EBS. Лучше после лабы 1 (minikube): там те же команды бесплатно.

Проверено Claude (10.12): `terraform validate` — OK (модули eks 21.x, vpc 6.x). В AWS не создавалось.

> [!warning] Деньги — самая дорогая лаба
> Control plane EKS ≈ 0,10 $/ч, NAT gateway ≈ 0,05 $/ч + трафик, узлы Auto Mode (EC2 + надбавка Auto Mode), диски EBS. За 3 часа — порядка нескольких долларов (оценка, сверить с калькулятором).
> **Версия Kubernetes:** только в стандартной поддержке — в extended support control plane стоит ≈ 0,60 $/ч. Проверить: `aws eks describe-cluster-versions --query 'clusterVersions[].[clusterVersion,versionStatus]' --output table` и поменять `kubernetes_version`.
> **Удаление по порядку (шаг 8)**, иначе останутся EBS-диски и балансировщики, которые Terraform не видит.

## 0. Создать кластер

```bash
cd lab/06_ha_cloud/6_eks_zalando
terraform init
terraform plan            # VPC (3 private + 3 public подсети, NAT), EKS — сколько ресурсов?
terraform apply           # 15–20 мин
$(terraform output -raw configure_kubectl)
kubectl get nodes         # пусто — в Auto Mode узлы появятся, когда будут поды
kubectl apply -f storageclass.yaml
```

## 1. Оператор

```bash
helm repo add postgres-operator-charts https://opensource.zalando.com/postgres-operator/charts/postgres-operator
helm install postgres-operator postgres-operator-charts/postgres-operator
kubectl get pods -w
kubectl get nodes -L topology.kubernetes.io/zone       # Auto Mode поднял узел под оператор
```

## 2. Кластер PostgreSQL в 3 зонах

```bash
kubectl apply -f acid-pglab-eks.yaml
kubectl get pods -l cluster-name=acid-pglab -L spilo-role -o wide -w
kubectl get nodes -L topology.kubernetes.io/zone
kubectl get pvc
kubectl exec -it acid-pglab-0 -- patronictl list        # Leader, Sync Standby, Replica
```
❓ Журнал: в каких зонах поды? Если два в одной зоне — почему (по умолчанию оператор не требует разных зон; как это исправить: `enablePodAntiAffinity` в конфиге оператора / `topologySpreadConstraints`). В какой зоне создан каждый EBS-диск (`kubectl get pv -o wide`) — диск **привязан к зоне**, под с ним не переедет в другую зону.

## 3. Данные

Как в лабе 1, шаг 3 (port-forward на `svc/acid-pglab`, секрет `app-owner.acid-pglab.credentials...`): создать `payments`, 100 000 строк.

## 4. PodDisruptionBudget и обслуживание узла

```bash
kubectl get pdb
kubectl get pod -l spilo-role=master -o wide            # узел лидера
kubectl drain <узел лидера> --ignore-daemonsets --delete-emptydir-data
```
❓ Что сделал PDB, что сделал оператор (переключил лидера перед выселением?), сколько был недоступен primary.

## 5. Отказ узла

```bash
kubectl get pod -l spilo-role=master -o wide
aws ec2 terminate-instances --instance-ids <id узла лидера>     # id: kubectl get node <узел> -o jsonpath='{.spec.providerID}'
kubectl exec -it <другой под> -- patronictl list
```
❓ Сколько до нового лидера, потеряны ли данные (sync → нет), где поднялся под старого лидера (тот же AZ — из-за диска).

## 6. Синхронная реплика и RPO

```sql
SHOW synchronous_standby_names;
SELECT application_name, sync_state FROM pg_stat_replication;
```
❓ RPO = 0 внутри региона. Что нужно для DR в другой регион (standby-кластер Zalando из бэкапа в S3 — `standby` в манифесте; здесь не делаем).

## 7. (по желанию) Бэкап в S3 через WAL-G

Требует IAM-роли для подов (Pod Identity) и настройки оператора (`WAL_S3_BUCKET`). Делать, только если останется время — по документации Zalando «Setup S3 bucket for WAL-E/WAL-G».

## 8. Удаление — строго по порядку

```bash
kubectl delete postgresql acid-pglab
kubectl get pvc,pv                       # дождаться удаления (reclaimPolicy: Delete)
helm uninstall postgres-operator
kubectl get svc -A | grep LoadBalancer   # не должно быть
terraform destroy
aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].VolumeId'   # осиротевшие диски — удалить
```
