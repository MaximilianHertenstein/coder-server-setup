#!/bin/bash
# Nur synthetische Daten, keine gespeicherte Coder-Sitzung und kein Netz.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export XDG_CONFIG_HOME=$work MAINTENANCE_URL=https://test.invalid
export CREDENTIALS_DIRECTORY=$work
read_hash=$(tools/maintenance.sh keygen read)
write_hash=$(tools/maintenance.sh keygen write)
test "$read_hash" = "$(tools/maintenance.sh keygen read)"
test "$write_hash" != "$read_hash"
if MAINTENANCE_URL=https://other.invalid tools/maintenance.sh health 2>/dev/null; then exit 1; fi
echo 'PASS: Wartungsschlüssel nach Ziel und Rolle getrennt'

python3 -IB - "$read_hash" "$write_hash" <<'PY'
import contextlib, io, json, os, sys, time
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

sys.path.insert(0, "scripts/lib")
import maintenance as m

root = Path(os.environ["CREDENTIALS_DIRECTORY"])
config = root / "access_config.token"
read, write = [(root / "coder-maintenance" / f"test.invalid-{k}.token").read_text()
               for k in ("read", "write")]
auth = dict(read=sys.argv[1], write=sys.argv[2], until=time.time()+300, upstream="PRIVATE-token")
log = io.StringIO()

def request(path, status, key=read, method="GET", **extra):
    env = dict(HTTP_AUTHORIZATION="Bearer "+key, PATH_INFO=m.PREFIX+path, REQUEST_METHOD=method, **extra)
    codes = []
    with contextlib.redirect_stderr(log):
        body = b"".join(m.application(env, lambda s, h: codes.append(int(s[:3])))).decode()
    assert codes == [status], (path, codes)
    assert all(v not in body+log.getvalue() for v in ["PRIVATE", read, write, ws["id"], "192.0.2.1"])
    return json.loads(body)

active = str(uuid4())
ws = dict(id=str(uuid4()), owner_name="PRIVATE", name="PRIVATE", template_name="python",
          template_active_version_id=active, latest_build=dict(
              id=str(uuid4()), status="stopped", template_version_id=str(uuid4()),
              job=dict(error="PRIVATE 192.0.2.1: connection refused")))
page = {"workspaces": [ws], "count": 1}
with patch.object(m, "coder") as api:
    request("health", 404)
    config.write_text(json.dumps(auth))
    request("workspaces", 401, "a"*64)
    request("workspaces", 403, read, "POST")
    request("workspaces", 400, QUERY_STRING="q=PRIVATE")
    request("workspaces", 400, write, "POST", CONTENT_LENGTH="1")
    request("users", 404)
    request("workspaces/WS-"+"a"*20+"/"+"b"*20+"/delete", 404, write, "POST")
    config.write_text(json.dumps(dict(auth, until=0)))
    request("workspaces", 401, write, "POST")
    api.assert_not_called()
    config.write_text(json.dumps(auth))
    print("PASS: Gesperrt, falscher Schlüssel, Leserechte, Ablauf und fremde Operationen")

    for template in ("java-intellij", "agda", "haskell", "PRIVATE"):
        api.return_value = [dict(name=template, active_version_id=active, created_by_name="PRIVATE")]
        expected = "java-intellij" if template == "java-intellij" else "other"
        assert request("templates", 200) == [dict(template=expected, active_version=active)]
    other = dict(ws, id=str(uuid4()), template_name="PRIVATE")
    api.side_effect = [dict(page, count=2), dict(workspaces=[other], count=2)]
    rows = request("workspaces", 200)
    row, = [r for r in rows if r["template"] == "python"]
    assert row["error"] == "connection_refused" and row["outdated"]
    api.side_effect = [dict(page, count=2)]*2
    request("workspaces", 502)
    api.side_effect = ValueError("PRIVATE")
    request("workspaces", 502)
    print("PASS: Pseudonyme, Fehlerklassen, Pagination und keine Rohdaten bei Fehlern")

    path = f"workspaces/{row['id']}/{row['revision']}/"
    for action, target in [("start", ws), ("stop", ws), ("update", dict(ws, template_name="other")),
                           ("update", dict(ws, template_active_version_id=str(uuid4()))),
                           ("update", dict(ws, latest_build=dict(ws["latest_build"], id=str(uuid4()))))]:
        api.reset_mock()
        api.side_effect = [page, target]
        request(path+action, 409, write, "POST")
        assert api.call_count == 2
    api.side_effect = [page, ws, dict(workspace_id=ws["id"], transition="stop", name="PRIVATE")]
    request(path+"update", 202, write, "POST")
    api.assert_called_with(auth["upstream"], f"workspaces/{ws['id']}/builds",
                           dict(transition="stop", template_version_id=active))
    assert "accepted update "+row["id"] in log.getvalue()
    print("PASS: Zustands- und Versionsprüfung, Update bleibt gestoppt, pseudonymes Journal")
PY
