# Аудит безопасности подов в audit-zone

На стенде Minikube v1.39.0 с Kubernetes v1.37.0 и Gatekeeper v3.24.0 все три небезопасных пода получили HTTP 403. API-сервер создал три исправленных пода (HTTP 201). Каждый Nginx работает с UID 101 и проходит HTTP-проверку на порту 8080.

| Нарушение | Как исправлено | Ограничение Gatekeeper |
| --- | --- | --- |
| [Привилегированный контейнер](insecure-manifests/01-privileged-pod.yaml) | [Отключены привилегии и повышение прав](secure-manifests/01-secure.yaml) | `no-privileged` |
| [Монтирование каталога узла](insecure-manifests/02-hostpath-pod.yaml) | [Вместо hostPath используется emptyDir](secure-manifests/02-secure.yaml) | `no-hostpath` |
| [Запуск с UID 0](insecure-manifests/03-root-user-pod.yaml) | [Заданы runAsNonRoot и UID 101](secure-manifests/03-secure.yaml) | `nonroot-readonly` |
| Корневая файловая система доступна на запись | У всех контейнеров `readOnlyRootFilesystem: true`. Для [временных файлов Nginx][nginx] выделен `/tmp` | `nonroot-readonly` |

[Pod Security Admission][psa] применяет уровень `restricted` в [audit-zone](01-create-namespace.yaml). Три [ограничения Gatekeeper](gatekeeper/constraints/) действуют в режиме `deny` по метке пространства имён `container-policy: audit-zone`. [Шаблон runasnonroot.yaml](gatekeeper/constraint-templates/runasnonroot.yaml) отдельно проверяет запуск без root и защиту корневой файловой системы. Учитываются обычные, инициализирующие и временные контейнеры, включая переопределение настроек пода.

## Проверка готового стенда

Выполните из `Task7` в Bash. Нужны `kubectl`, `jq` и `sed`. Скрипты используют профиль `prop-security` и отдельный файл `~/.kube/prop-security/admin.conf`.

```bash
./verify/verify-admission.sh
./verify/validate-security.sh
```

- [verify-admission.sh](verify/verify-admission.sh) проверяет причину каждого отказа PSA, допуск трёх исправленных манифестов и отсутствие небезопасных подов. Ошибка подключения или некорректный YAML приведут к провалу проверки.
- [validate-security.sh](verify/validate-security.sh) проверяет отказ вебхука `validation.gatekeeper.sh` в `audit-zone` при отсутствующем или ложном `readOnlyRootFilesystem`. Для остальных проверок скрипт создаёт временное пространство `gatekeeper-check-*` с той же меткой Gatekeeper и без `restricted`. Это позволяет увидеть решение вебхука отдельно от PSA. Все пробные запросы создания подов используют `--dry-run=server`. При выходе скрипт удаляет временное пространство.

Оба скрипта должны завершиться с кодом `0`. Все три исправленных пода должны быть `Ready`. Для каждого ограничения ожидаются `deny` и `TOTAL-VIOLATIONS = 0`. [Аудит Gatekeeper][gkaudit] проверяет сохранённые ресурсы. Отклонённые запросы видны в журнале API-сервера.

## Развёртывание с нуля

Нужны Docker и Minikube. Выполняйте блоки в одном терминале из `Task7`. [Политика аудита](audit-policy.yaml) подключается с хоста при старте кластера. Из каталога стенда монтируется только папка с политикой.

```bash
lab="$HOME/.kube/prop-security"
mkdir -p -m 700 "$lab" "$lab/policy"
install -m 600 audit-policy.yaml "$lab/policy/audit-policy.yaml"
KUBECONFIG="$lab/admin.conf" minikube start -p prop-security \
  --driver=docker --cpus=2 --memory=3584 \
  --mount-string="$lab/policy:/etc/ssl/certs/prop-security" \
  --extra-config=apiserver.enable-admission-plugins=PodSecurity \
  --extra-config=apiserver.audit-policy-file=/etc/ssl/certs/prop-security/audit-policy.yaml \
  --extra-config=apiserver.audit-log-path=/var/log/audit.log \
  --extra-config=apiserver.audit-log-maxage=1 \
  --extra-config=apiserver.audit-log-maxbackup=1 \
  --extra-config=apiserver.audit-log-maxsize=100

k=(kubectl --kubeconfig="$lab/admin.conf" --context=prop-security)
"${k[@]}" apply -f 01-create-namespace.yaml
./verify/verify-admission.sh
```

Установите [Gatekeeper][install] и дождитесь регистрации типов ограничений.

```bash
"${k[@]}" apply --server-side -f https://raw.githubusercontent.com/open-policy-agent/gatekeeper/v3.24.0/deploy/gatekeeper.yaml
"${k[@]}" -n gatekeeper-system rollout status deployment/gatekeeper-controller-manager --timeout=180s
"${k[@]}" -n gatekeeper-system rollout status deployment/gatekeeper-audit --timeout=180s

"${k[@]}" apply -f gatekeeper/constraint-templates/
"${k[@]}" wait --for=jsonpath='{.status.created}'=true -f gatekeeper/constraint-templates/ --timeout=90s
"${k[@]}" wait --for=condition=Established --timeout=60s \
  crd/k8snoprivileged.constraints.gatekeeper.sh \
  crd/k8snohostpath.constraints.gatekeeper.sh \
  crd/k8snonrootreadonly.constraints.gatekeeper.sh
"${k[@]}" apply -f gatekeeper/constraints/
"${k[@]}" apply -f secure-manifests/
"${k[@]}" -n audit-zone wait --for=condition=Ready -f secure-manifests/ --timeout=150s
./verify/validate-security.sh
```

В [установочном манифесте Gatekeeper](https://raw.githubusercontent.com/open-policy-agent/gatekeeper/v3.24.0/deploy/gatekeeper.yaml) у `validation.gatekeeper.sh` задано `failurePolicy: Ignore`. Если вебхук недоступен, PSA продолжит работать, а дополнительная проверка `readOnlyRootFilesystem` может быть пропущена. Скрипт требует явного отказа вебхука и в таком случае завершится с ошибкой.

## Журнал API-сервера

[Политика аудита][audit] фиксирует запросы изменения подов в `audit-zone`, изменения настроек Gatekeeper и решения о допуске. Для Secret сохраняются только метаданные. Чтобы посмотреть последние решения, прочитайте журнал из контейнера API-сервера на узле Minikube.

```bash
KUBECONFIG="$HOME/.kube/prop-security/admin.conf" minikube -p prop-security ssh -- \
  'sudo cat "/proc/$(pidof kube-apiserver)/root/var/log/audit.log"' |
  jq -r 'select(.stage == "ResponseComplete" and .verb == "create"
    and .objectRef.namespace == "audit-zone" and .objectRef.resource == "pods")
    | [.requestReceivedTimestamp, .user.username, .objectRef.name,
       .responseStatus.code, (.requestURI | contains("dryRun")),
       (.responseStatus.message // "")] | @tsv' | tail -15
```

Пятый столбец показывает, был ли запрос пробным. Для `check-readonly` ожидается HTTP 403 с именем ограничения `[nonroot-readonly]`.

[psa]: https://kubernetes.io/docs/concepts/security/pod-security-admission/
[nginx]: https://github.com/nginx/docker-nginx-unprivileged
[gkaudit]: https://open-policy-agent.github.io/gatekeeper/website/docs/audit/
[install]: https://open-policy-agent.github.io/gatekeeper/website/docs/install/
[audit]: https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/
