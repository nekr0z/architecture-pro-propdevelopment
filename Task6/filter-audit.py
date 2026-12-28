#!/usr/bin/env python3
"""Отобрать события Kubernetes Audit из построчного JSON и вывести JSON-массив."""

import argparse
import json
import sys
from datetime import datetime
from urllib.parse import unquote, urlsplit


def pick(obj, *fields):
    return {key: obj[key] for key in fields if key in obj}


def privileged_containers(spec):
    result = {}
    for key in ("containers", "initContainers", "ephemeralContainers"):
        for container in spec.get(key) or []:
            if (container.get("securityContext") or {}).get("privileged") is True:
                details = pick(container, "name", "image")
                details["securityContext"] = {"privileged": True}
                result.setdefault(key, []).append(details)
    return result


def extract(event):
    ref = event.get("objectRef") or {}
    resource = ref.get("resource")
    verb = event["verb"]
    uri = event.get("requestURI", "")
    request = event.get("requestObject") or {}
    response = event.get("responseObject") or {}
    # Для JSON Patch тело запроса — список операций. Итоговый объект есть в ответе.
    field, obj = "requestObject", request
    if not isinstance(request, dict) or not request:
        field, obj = "responseObject", response

    # Переносим только нужные поля. Тела Secret и переменные окружения не копируем.
    row = pick(event, "auditID", "requestReceivedTimestamp", "stage", "verb", "objectRef")
    row["user"] = pick(event.get("user") or {}, "username", "groups")
    if event.get("impersonatedUser"):
        row["impersonatedUser"] = pick(event["impersonatedUser"], "username")
    row["responseStatus"] = pick(event.get("responseStatus") or {}, "code", "reason")
    row["annotations"] = pick(
        event.get("annotations") or {},
        "authorization.k8s.io/decision",
        "pod-security.kubernetes.io/enforce-policy",
    )

    if resource == "secrets" and verb in ("get", "list", "watch"):
        return row

    if resource == "selfsubjectaccessreviews" and verb == "create":
        attrs = request.get("spec", {}).get("resourceAttributes", {})
        if attrs.get("resource") == "secrets":
            row["requestObject"] = {"spec": {"resourceAttributes": attrs}}
            row["responseObject"] = {"status": pick(response.get("status", {}), "allowed", "reason")}
            return row

    if resource == "pods" and ref.get("subresource") == "exec" and verb in ("get", "create"):
        row["requestURI"] = uri
        return row

    if verb in ("create", "patch", "update"):
        if resource == "pods" and ref.get("subresource") in (None, "ephemeralcontainers"):
            containers = privileged_containers(obj.get("spec") or {})
            if containers:
                row[field] = {"spec": containers}
                return row
        if resource in ("rolebindings", "clusterrolebindings"):
            if obj.get("roleRef", {}).get("name") == "cluster-admin":
                row[field] = pick(obj, "roleRef", "subjects")
                return row

    # Упоминание флага --audit-policy-file в описании API-сервера не означает удаления.
    if verb in ("delete", "deletecollection", "patch", "update"):
        path = unquote(urlsplit(uri).path)
        if "audit-policy" in path or "audit-policy" in (ref.get("name") or ""):
            row["requestURI"] = uri
            return row


def timestamp(value):
    dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if dt.tzinfo is None:
        raise ValueError("Укажите часовой пояс")
    return dt


def select_events(log, since):
    selected = {}
    stages = {"RequestReceived": 0, "ResponseStarted": 1, "ResponseComplete": 2, "Panic": 2}
    for number, line in enumerate(log, 1):
        if not line.strip():
            continue
        try:
            event = json.loads(line)
            if since and timestamp(event["requestReceivedTimestamp"]) < since:
                continue
            row = extract(event)
            if not row:
                continue
            # У поточного exec несколько стадий с одним auditID. Берём последнюю.
            key = row["auditID"]
            if key not in selected or stages[row["stage"]] > stages[selected[key]["stage"]]:
                selected[key] = row
        except (ValueError, KeyError, TypeError) as err:
            raise ValueError(f"{log.name}, строка {number}: {err}") from err
    return sorted(selected.values(), key=lambda row: row["requestReceivedTimestamp"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", help="файл audit.log")
    parser.add_argument("--since", type=timestamp, help="начало интервала в ISO 8601 с часовым поясом")
    args = parser.parse_args()
    try:
        with open(args.log, encoding="utf-8") as log:
            rows = select_events(log, args.since)
    except (OSError, ValueError) as err:
        parser.error(str(err))

    json.dump(rows, sys.stdout, ensure_ascii=False, indent=2)
    print()


if __name__ == "__main__":
    main()
