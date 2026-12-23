# Лаба 1. PostgreSQL в Kubernetes через оператор Zalando (≈2–3 ч)

Закрывает: Kubernetes, оператор Zalando для PostgreSQL, HA / failover, Patroni.

Что понять в итоге:
- оператор = программа в кластере, которая по манифесту `kind: postgresql` создаёт StatefulSet, сервисы, секреты и следит за ними;
- внутри каждого пода — Spilo = PostgreSQL + **Patroni**; лидер хранится не в etcd, а в Kubernetes API;
- failover делает Patroni, а не Kubernetes.

## 0. Подготовка

```bash
minikube start --cpus=4 --memory=6g
kubectl get nodes

helm repo add postgres-operator-charts https://opensource.zalando.com/postgres-operator/charts/postgres-operator
helm repo update
helm install postgres-operator postgres-operator-charts/postgres-operator
kubectl get pods -l app.kubernetes.io/name=postgres-operator      # Running
kubectl get crd | grep acid                                       # postgresqls.acid.zalan.do — новый тип ресурса
```

## 1. Кластер из 3 узлов

```bash
kubectl apply -f acid-pglab.yaml
kubectl get postgresql                     # STATUS: Creating → Running
kubectl get pods -l cluster-name=acid-pglab -L spilo-role -w      # кто master, кто replica
kubectl get statefulset,svc,secret,pvc | grep acid-pglab
```
❓ Записать в журнал: какие объекты создал оператор и зачем каждый (StatefulSet, 2 сервиса — какой куда ведёт, секреты, PVC).

## 2. Patroni внутри пода

```bash
kubectl exec -it acid-pglab-0 -- patronictl list
kubectl exec -it acid-pglab-0 -- patronictl show-config
```
❓ Кто Leader, у кого Lag, что в `show-config` (ttl, loop_wait, maximum_lag_on_failover).

## 3. Подключение и данные

```bash
export PGPASSWORD=$(kubectl get secret app-owner.acid-pglab.credentials.postgresql.acid.zalan.do -o jsonpath='{.data.password}' | base64 -d)
kubectl port-forward svc/acid-pglab 6432:5432 &          # сервис acid-pglab всегда ведёт на лидера
psql "host=localhost port=6432 dbname=app user=app_owner sslmode=require" 
```
```sql
SELECT inet_server_addr(), pg_is_in_recovery();
SELECT ssl, version FROM pg_stat_ssl WHERE pid = pg_backend_pid();   -- TLS включён? (пригодится для compliance)
CREATE TABLE payments (id bigserial PRIMARY KEY, amount numeric, created_at timestamptz DEFAULT now());
INSERT INTO payments (amount) SELECT random()*1000 FROM generate_series(1, 100000);
```

## 4. Плановое переключение (switchover)

```bash
kubectl exec -it acid-pglab-0 -- patronictl list
kubectl exec -it acid-pglab-0 -- patronictl switchover --leader <текущий лидер> --candidate <реплика> --force
kubectl get pods -l cluster-name=acid-pglab -L spilo-role
```
❓ Сколько секунд был недоступен лидер (`psql` в цикле: `while true; do psql ... -c 'select now()'; sleep 1; done`)? Port-forward оборвётся — перезапустить.

## 5. Авария (failover)

```bash
kubectl delete pod <под-лидер>                   # «упал» primary
kubectl exec -it <другой под> -- patronictl list  # кто стал лидером, через сколько
kubectl get pods -l cluster-name=acid-pglab -L spilo-role -w   # удалённый под вернулся — уже репликой
```
```sql
SELECT count(*) FROM payments;   -- 100000, данные на месте
```
❓ В журнал: кто выбрал нового лидера (Patroni), что сделал Kubernetes (только пересоздал под), как старый лидер вернулся репликой (pg_rewind / реинициализация — смотреть `kubectl logs`).

## 6. Синхронная реплика

Раскомментировать блок `patroni: synchronous_mode: true` в `acid-pglab.yaml`:
```bash
kubectl apply -f acid-pglab.yaml
kubectl exec -it acid-pglab-0 -- patronictl list       # роль Sync Standby
```
❓ Что даёт sync (RPO = 0 при failover) и чем платим (задержка COMMIT; если sync-реплика упала — Patroni назначит другую).

## 7. Масштабирование и изменение параметров

```bash
# numberOfInstances: 2 → apply → какой под удалён?
# spec.postgresql.parameters: { log_min_duration_statement: "500" } → apply
kubectl exec -it acid-pglab-0 -- patronictl list       # Pending restart?
```

## 8. Безопасность (для вопроса про compliance)

```sql
SELECT name FROM pg_available_extensions WHERE name IN ('pgaudit', 'pg_stat_statements');
SHOW shared_preload_libraries;
SHOW password_encryption;      -- scram-sha-256?
\du                            -- какие роли создал оператор
```
❓ Есть ли pgaudit в образе и подгружен ли он — это не проверено, посмотреть самой.

## 9. Удаление

```bash
kubectl delete postgresql acid-pglab
helm uninstall postgres-operator
minikube stop
```
