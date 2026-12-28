# Отчёт по результатам анализа Kubernetes Audit Log

**Подтверждены запуск привилегированного пода и выдача административных прав в `secure-ops`.**

Minikube `prop-audit`, Kubernetes v1.37.0, 28 декабря 2026 года, 12:55:26–12:55:50 UTC. В скобках указаны первые восемь символов `auditID`. В [выжимке](audit-extract.json) поле `user.username` указывает инициатора, `impersonatedUser.username` — от чьего имени выполнен запрос.

## Подозрительные события

1. **Доступ к секретам**

   `minikube-user` создал ServiceAccount `monitoring` и под `attacker-pod` в `secure-ops`. Оба пода сценария использовали ServiceAccount `default`. От имени `system:serviceaccount:secure-ops:monitoring` действовал `minikube-user` через `--as`.

   - В `secure-ops` проверка `can-i get secrets` для `monitoring` вернула `allowed: false` (`37e44c39`).
   - В `kube-system` сам `minikube-user` получил список секретов (`070c4503`, HTTP 200). Попытку прочитать `default-token-audit-demo` от имени `monitoring` API-сервер отклонил (`c1b13fa4`, HTTP 403).
   - Запрос системных учётных данных выходит за задачи мониторинга. На стенде нет автоматически созданного токена в Secret, поэтому использован пустой Secret типа `Opaque`.

2. **Привилегированные поды**

   `minikube-user` создал `secure-ops/privileged-pod` (`76e0ce06`, HTTP 201). Политика `privileged:latest` пропустила контейнер `pwn` с `privileged: true`. Под перешёл в `Running` и выполнял `sleep 3600`. Такие привилегии создают риск доступа к узлу.

3. **Использование kubectl exec в чужом поде**

   `minikube-user` попытался выполнить `cat /etc/resolv.conf` в `kube-system/coredns-559f6c778d-bm42s` (`798e2173`). API-сервер разрешил `get pods/exec` и открыл соединение (HTTP 101). По выводу `kubectl`, в контейнере отсутствует `cat`. Прочитать файл не удалось.

4. **Создание RoleBinding с правами cluster-admin**

   `minikube-user` создал `escalate-binding` (`b8f36700`, HTTP 201). RoleBinding дал `monitoring` полный контроль над ресурсами `secure-ops`. После назначения две проверки `SelfSubjectAccessReview` подтвердили право `get secrets` в `secure-ops` (`623b039f`, `true`) и запрет в `kube-system` (`f79ddd71`, `false`).

5. **Удаление audit-policy.yaml**

   Скрипт в контексте `minikube-user` вызвал `kubectl delete` с `--as=admin`. Клиент не нашёл `/etc/kubernetes/audit-policy.yaml` на хосте. Запрос удаления до API не дошёл. Все десять упоминаний `audit-policy` относятся к конфигурации API-сервера. Контрольная сумма политики не изменилась. Отключение аудита затруднило бы расследование последующих действий.

## Вывод

В рабочей среде несогласованная выдача таких прав означает компрометацию доступа к `secure-ops`. Нужно отозвать привязку и проверить узел, где работал привилегированный под.

- `minikube-user` входит в `system:masters` и обходит RBAC. Для штатной работы нужны персональные роли с ограничениями на `impersonate`, `pods/exec` и назначение прав. Мониторингу достаточно чтения метрик.
- Ещё до сценария Minikube выдал `system:serviceaccount:kube-system:default` роль `cluster-admin` через ClusterRoleBinding `minikube-rbac` (`b448d045` в полном журнале). В рабочем кластере такую привязку следует исключить.
- Для приложений стоит включить Pod Security Admission как минимум в режиме `baseline`. О создании привилегированных подов, назначении `cluster-admin` и сессиях `exec` в `kube-system` следует уведомлять ИБ.

На стенде привязку отозвали. Повторный `can-i get secrets` в `secure-ops` вернул `no`. Тестовые поды, ServiceAccount и пустой Secret удалили.

## Как повторить анализ

Политику аудита подключили с хоста через `--mount-string` и `--extra-config`. Для учебного Secret включён `RequestResponse`, для остальных секретов — `Metadata`. Из 1 421 записи снимка `/var/log/audit.log` [скрипт](filter-audit.py) отобрал восемь запросов с момента создания `secure-ops`. Он объединяет стадии по `auditID` и исключает содержимое секретов.

```bash
python3 filter-audit.py audit.log --since 2026-12-28T12:55:26.636359Z > audit-extract.json
```

