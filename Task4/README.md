# Доступ к Kubernetes в PropDevelopment

У каждого домена своё пространство имён. Разработчики видят состояние приложений своей команды, инженеры эксплуатации дополнительно управляют квотами. Настройку приоритетов во всём кластере и чтение секретов поручаем разным группам.

## Роли и полномочия

| Роль  | Права роли | Группы пользователей |
| --- | --- | --- |
| `pd-cluster-viewer` (ClusterRole) | Во всём кластере только `get, list, watch` для `nodes` и `namespaces`. | Разработчики `pd-<домен>-viewers`, инженеры эксплуатации `pd-<домен>-ops` и дежурные DevOps-инженеры `pd-platform-ops`. |
| `pd-workload-viewer` (ClusterRole) | Только в своём домене `get, list, watch` для `pods`, `services`, `deployments.apps`, `replicasets.apps` и `statefulsets.apps`. | Разработчики `pd-<домен>-viewers` и инженеры эксплуатации `pd-<домен>-ops`. |
| `pd-quota-manager` (ClusterRole) | Только в своём домене `get, list, watch, create, update, patch` для `resourcequotas` и `limitranges`. Можно задать квоты команды и лимиты ресурсов для контейнеров. | Инженеры эксплуатации `pd-<домен>-ops`. |
| `pd-scheduling-manager` (ClusterRole) | Во всём кластере `get, list, watch, create, update, patch` для `priorityclasses.scheduling.k8s.io`. Можно настроить классы приоритета подов. | Дежурные DevOps-инженеры `pd-platform-ops`. Учебный пользователь `platform-ops`. |
| `pd-secret-reader` (Role) | В `pd-housing` только `get` для одного Secret с именем `smart-home-mtls`. Поле `resourceNames` ограничивает доступ по имени. Просмотр списка секретов запрещён. | Специалист по ИБ `pd-security`. Учебный пользователь `security-officer`. |

## Разделение по доменам

| Домен | Пространство имён | Разработчик и группа | Инженер эксплуатации и группа |
| --- | --- | --- | --- |
| Продажи | `pd-sales` | `sales-dev` → `pd-sales-viewers` | `sales-ops` → `pd-sales-ops` |
| ЖКУ | `pd-housing` | `housing-dev` → `pd-housing-viewers` | `housing-ops` → `pd-housing-ops` |
| Финансы | `pd-finance` | `finance-dev` → `pd-finance-viewers` | `finance-ops` → `pd-finance-ops` |
| Данные | `pd-data` | `data-dev` → `pd-data-viewers` | `data-ops` → `pd-data-ops` |

Роли `pd-workload-viewer` и `pd-quota-manager` назначаем через RoleBinding в каждом пространстве имён. Например, команда данных видит только свои поды и не может просматривать поды CRM продаж и ЖКУ. Для узлов, пространств имён и классов приоритета используем `ClusterRoleBinding`. Сотрудники, которые работают только с бизнес-приложениями, доступа к API Kubernetes не получают.

Для [интеграции с «Умным домом»](../Task3/README.md) предполагаем, что сертификат и закрытый ключ `smart-home-app` для связи с партнёром хранятся в `smart-home-mtls`. Чтение Secret раскрывает и ключ. Чтобы ограничить косвенный доступ к секретам, ни одна из ролей не позволяет создавать поды, менять приложения, выполнять команды в контейнерах или назначать права. Журналы подов тоже закрыты, поскольку в них могут оказаться персональные данные.

## Запуск

Нужны Bash, Docker, Minikube, `kubectl`, OpenSSL и `base64`. Выполните команды из каталога `Task4`. Для учебного кластера используем отдельный профиль и файл `admin.conf`. Текущий контекст `kubectl` останется прежним.

```bash
mkdir -p -m 700 "$HOME/.kube/prop-rbac"
KUBECONFIG="$HOME/.kube/prop-rbac/admin.conf" minikube start \
  --profile=prop-rbac --driver=docker --cpus=2 --memory=3072 \
  --extra-config=apiserver.authorization-mode=Node,RBAC

./01-create-users.sh
./02-create-roles.sh
./03-bind-roles.sh
```

Первый скрипт запрашивает у Kubernetes клиентские сертификаты на сутки. В сертификате X.509 поле `CN` задаёт имя пользователя, `O` — его группу. Личные kubeconfig с закрытыми ключами сохраняются в `~/.kube/prop-rbac/users/` с правами `600`. Повторный запуск первого скрипта заменяет файлы. Старые сертификаты действуют до истечения срока.

## Проверка прав

Команды выполняются от имени самих пользователей. Справа указан ожидаемый ответ. Команда `auth can-i` проверяет разрешение на операцию. Кластер остаётся пустым, приложение и секрет партнёра для проверки не нужны.

```bash
can_i() {
    local user=$1
    shift
    kubectl --kubeconfig="$HOME/.kube/prop-rbac/users/$user.conf" auth can-i "$@"
}

can_i sales-dev list nodes                                              # yes
can_i sales-dev list pods -n pd-sales                                   # yes
can_i sales-dev list pods -n pd-finance                                 # no
can_i sales-dev create resourcequotas -n pd-sales                       # no
can_i sales-ops create resourcequotas -n pd-sales                       # yes
can_i sales-ops create resourcequotas -n pd-finance                     # no
can_i platform-ops create priorityclasses                               # yes
can_i housing-ops get secrets/smart-home-mtls -n pd-housing             # no
can_i security-officer get secrets/smart-home-mtls -n pd-housing        # yes
can_i security-officer get secrets/other -n pd-housing                  # no
can_i security-officer list secrets -n pd-housing                       # no
```

