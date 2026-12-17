"""WSGI-Dienst für den Schulbetrieb. Nur neu aufgebautes JSON verlässt den Host."""

import hashlib
import hmac
import http.client
import json
import math
import os
import re
import socket
import ssl
import sys
import time
from http import HTTPStatus
from pathlib import Path
from urllib.parse import urlencode
from uuid import UUID


PREFIX = "/maintenance/v1/"
SCHOOL = {"cpp", "html-css", "java", "java-intellij", "pandoc-typst", "python", "sql"}
STATES = {"pending", "starting", "running", "stopping", "stopped", "failed",
          "canceling", "canceled", "deleting", "deleted"}
ERRORS = {
    "image_pull": "pull access denied|manifest unknown",
    "network_pool": "all predefined address pools|fully subnetted",
    "out_of_memory": "out of memory|oomkill",
    "connection_refused": "connection refused",
    "timeout": "deadline exceeded|timed out",
    "terraform_apply": "terraform apply",
}
METRICS = {
    "cpu_percent_5m": '100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m])))',
    "ram_percent": "100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)",
    "backup_age_seconds": "time() - coder_backup_last_success_timestamp_seconds",
    "provisioners": 'max(coderd_provisionerd_num_daemons{job="coder"})',
    "jobs": 'sum(coderd_provisionerd_jobs_current{job="coder"}) or vector(0)',
}


class LocalCoder(http.client.HTTPSConnection):
    def connect(self):
        # Kein Hairpin-NAT und keine Zielwahl über Host-Header, DNS oder HTTP_PROXY.
        with socket.create_connection(("127.0.0.1", 443), timeout=self.timeout) as raw:
            self.sock = ssl.create_default_context().wrap_socket(raw, server_hostname=self.host)


def fetch(conn, path, token=None, build=None):
    headers = {"Accept": "application/json"}
    if token:
        headers["Coder-Session-Token"] = token
    try:
        if build is None:
            conn.request("GET", path, headers=headers)
        else:
            headers["Content-Type"] = "application/json"
            conn.request("POST", path, json.dumps(build), headers)
        response = conn.getresponse()
        if response.status != (200 if build is None else 201):
            raise ValueError("upstream")
        return json.loads(response.read(16 * 1024 * 1024))
    finally:
        conn.close()


def coder(token, path, build=None):
    return fetch(LocalCoder(os.environ["DOMAIN_CODER"], timeout=8), "/api/v2/" + path, token, build)


def health():
    version = coder(None, "buildinfo")["version"]
    if not re.fullmatch(r"v?[0-9]+\.[0-9]+\.[0-9]+(?:\+[0-9a-f]{7,40})?", version):
        version = "unknown"
    values = {"coder": version}
    for key, query in METRICS.items():
        try:
            result = fetch(http.client.HTTPConnection("127.0.0.1", 9090, timeout=2),
                           "/api/v1/query?" + urlencode({"query": query}))
            row, = result["data"]["result"]
            n = float(row["value"][1])
            values[key] = round(n, 2) if math.isfinite(n) else None
        except (ValueError, KeyError, TypeError, IndexError, OSError, http.client.HTTPException):
            values[key] = None
    return values


def alias(token, text):
    return hmac.digest(token.encode(), text.encode(), "sha256").hex()[:20]


def template_name(name):
    return name if name in SCHOOL else "other"


def workspace(token, ws):
    wid = str(UUID(ws["id"]))
    build = ws["latest_build"]
    status = build["status"]
    if status not in STATES:
        raise ValueError("status")
    installed = str(UUID(build["template_version_id"]))
    active = str(UUID(ws["template_active_version_id"]))
    revision = ":".join([wid, str(UUID(build["id"])), status, installed, active])
    error = build["job"].get("error") or ""
    category = next((key for key, pattern in ERRORS.items() if re.search(pattern, error, re.I)),
                    "other" if error else None)
    return {
        "id": "WS-" + alias(token, wid),
        "revision": alias(token, revision),
        "template": template_name(ws["template_name"]),
        "version": installed, "active_version": active, "outdated": installed != active,
        "status": status, "error": category,
    }


def inventory(token):
    rows = {}
    total = None
    while True:
        page = coder(token, f"workspaces?limit=100&offset={len(rows)}")
        if total is None:
            total = page["count"]
        if type(total) is not int or page["count"] != total or not isinstance(page["workspaces"], list):
            raise ValueError("count")
        for ws in page["workspaces"]:
            row = workspace(token, ws)
            if row["id"] in rows:
                raise ValueError("duplicate")
            rows[row["id"]] = (str(UUID(ws["id"])), row)
        if len(rows) == total:
            return rows
        if not page["workspaces"] or len(rows) > total:
            raise ValueError("incomplete")


def change(token, until, name, revision, action):
    target = inventory(token).get(name)
    if not target:
        return 404, {"error": "unknown_workspace"}
    wid, _ = target
    ws = coder(token, "workspaces/" + wid)
    row = workspace(token, ws)
    if (row["id"] != name or row["revision"] != revision or row["template"] not in SCHOOL
            or ws.get("dormant_at") or ws.get("is_prebuild")):
        return 409, {"error": "refresh_inventory"}
    if action == "stop" and row["status"] == "running":
        payload = {"transition": "stop"}
    elif action == "start" and row["status"] == "stopped" and not row["outdated"]:
        payload = {"transition": "start"}
    elif action == "update" and row["status"] == "stopped" and row["outdated"]:
        payload = {"transition": "stop", "template_version_id": row["active_version"]}
    else:
        return 409, {"error": "invalid_state"}

    if time.time() >= until:
        return 403, {"error": "expired"}
    # Auch ein Verbindungsabbruch kann einen bereits angenommenen Auftrag bedeuten.
    print(f"request {action} {name} {revision}", file=sys.stderr, flush=True)
    try:
        result = coder(token, f"workspaces/{wid}/builds", payload)
        if result["workspace_id"] != wid or result["transition"] != payload["transition"]:
            raise ValueError("unexpected build")
    except Exception:
        print(f"unconfirmed {action} {name} {revision}", file=sys.stderr, flush=True)
        raise
    print(f"accepted {action} {name} {revision}", file=sys.stderr, flush=True)
    return 202, {"status": "requested"}


def dispatch(env, auth):
    supplied = env.get("HTTP_AUTHORIZATION", "")
    if not re.fullmatch(r"Bearer [0-9a-f]{64}", supplied):
        return 401, {"error": "unauthorized"}
    digest = hashlib.sha256(supplied[7:].encode()).hexdigest()
    write = (hmac.compare_digest(digest, auth.get("write", ""))
             and time.time() < auth.get("until", 0))
    if not write and not hmac.compare_digest(digest, auth["read"]):
        return 401, {"error": "unauthorized"}
    if env.get("QUERY_STRING") or env.get("CONTENT_LENGTH") not in (None, "", "0") or env.get("HTTP_TRANSFER_ENCODING"):
        return 400, {"error": "no_parameters"}
    path = env["PATH_INFO"]
    token = auth["upstream"]
    if env["REQUEST_METHOD"] == "GET":
        if path == PREFIX + "health":
            return 200, health()
        if path == PREFIX + "templates":
            return 200, [{"template": template_name(t["name"]),
                          "active_version": str(UUID(t["active_version_id"]))}
                         for t in coder(token, "templates")]
        if path == PREFIX + "workspaces":
            # Coder sortiert u.a. nach Benutzernamen. Diese Reihenfolge nicht weitergeben.
            rows = inventory(token)
            return 200, [rows[key][1] for key in sorted(rows)]
    if env["REQUEST_METHOD"] == "POST":
        if not write:
            return 403, {"error": "read_only"}
        match = re.fullmatch(PREFIX + r"workspaces/(WS-[0-9a-f]{20})/([0-9a-f]{20})/(start|stop|update)", path)
        if match:
            return change(token, auth["until"], *match.groups())
    return 404, {"error": "unknown_operation"}


def application(env, start_response):
    try:
        file = Path(os.environ["CREDENTIALS_DIRECTORY"]) / "access_config.token"
        if not file.exists():
            code, data = 404, {"error": "disabled"}
        else:
            code, data = dispatch(env, json.loads(file.read_bytes()))
    except Exception:
        # Keine Upstream-Antworten, Exception-Texte, Pfade oder Header protokollieren.
        code, data = 502, {"error": "upstream_unavailable"}
    start_response(f"{code} {HTTPStatus(code).phrase}",
                   [("Content-Type", "application/json"), ("Cache-Control", "no-store")])
    return [json.dumps(data, allow_nan=False).encode()]
