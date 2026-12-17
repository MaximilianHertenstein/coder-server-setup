"""Grafana-Dashboard „Server-Last“ für das Provisioning erzeugen."""

import json


def panel(number, title, x, y, unit, targets, *, description=None, multi=False,
          width=12, fill=10, **limits):
    return {
        "id": number, "type": "timeseries", "title": title,
        **({"description": description} if description else {}),
        "gridPos": {"h": 8, "w": width, "x": x, "y": y},
        "datasource": {"type": "prometheus", "uid": "coder-prometheus"},
        "fieldConfig": {
            "defaults": {"unit": unit, "min": 0, **limits,
                         "custom": {"drawStyle": "line", "lineWidth": 1, "fillOpacity": fill}},
            "overrides": [],
        },
        "options": {
            "legend": {"displayMode": "list", "placement": "bottom", "showLegend": True},
            "tooltip": {"mode": "multi" if multi else "single", "sort": "none"},
        },
        "targets": [
            {"refId": ref, "expr": expr, "legendFormat": legend}
            for ref, expr, legend in targets
        ],
    }


WORKSPACE = 'image!="", name=~"coder-.+", name!~"coder-(prometheus|node-exporter|grafana|caddy|postgres|cadvisor)"'
CONTAINER = f'{{job="cadvisor", {WORKSPACE}}}'
CPU = f'{{job="cadvisor", cpu="total", {WORKSPACE}}}'
DISK = '{device=~"sd[a-z]+|vd[a-z]+|nvme[0-9]+n[0-9]+|xvd[a-z]+"}'
ROOT = '{mountpoint="/",fstype!~"tmpfs|overlay"}'

dashboard = {
    "id": None,
    "uid": "server-load",
    "title": "Server-Last",
    "tags": ["coder"],
    "timezone": "browser",
    "schemaVersion": 39,
    "version": 0,
    "editable": True,
    "graphTooltip": 1,
    "refresh": "1m",
    "time": {"from": "now-6h", "to": "now"},
    "panels": [
        panel(1, "CPU-Auslastung", 0, 0, "percent", [
            ("A", '100 - (avg(rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)', "Gesamt"),
        ], max=100),
        panel(2, "Arbeitsspeicher belegt", 12, 0, "percent", [
            ("A", '100 * (1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes))', "belegt"),
        ], max=100),
        panel(3, "Load-Average", 0, 8, "short", [
            ("A", 'node_load1', "1 Min"),
            ("B", 'node_load5', "5 Min"),
            ("C", 'node_load15', "15 Min"),
        ], fill=0, multi=True),
        panel(4, "Wurzelpartition belegt", 12, 8, "percent", [
            ("A", f'100 * (1 - (node_filesystem_avail_bytes{ROOT} / node_filesystem_size_bytes{ROOT}))', "/"),
        ], max=100),
        panel(5, "CPU iowait", 0, 16, "percent", [
            ("A", 'avg(rate(node_cpu_seconds_total{mode="iowait"}[5m])) * 100', "iowait"),
        ], max=100, description="Anteil der CPU-Zeit, in der auf I/O gewartet wurde. Hohe Werte zeigen eine langsame Platte oder viele parallele Starts, nicht Rechenlast."),
        panel(6, "Disk-I/O-Auslastung", 12, 16, "percent", [
            ("A", f'100 * rate(node_disk_io_time_seconds_total{DISK}[5m])', "{{device}}"),
        ], max=100, multi=True, description="Anteil der Zeit, in der das Gerät I/O-Anfragen bedient hat. 100 % heißt dauerhaft beschäftigt."),
        panel(7, "Disk-Durchsatz", 0, 24, "Bps", [
            ("A", f'rate(node_disk_read_bytes_total{DISK}[5m])', "lesen {{device}}"),
            ("B", f'rate(node_disk_written_bytes_total{DISK}[5m])', "schreiben {{device}}"),
        ], multi=True, description="Gelesene und geschriebene Bytes pro Sekunde. Der Peak beim Workspace-Start zeigt Image-Build und MySQL-Seed."),
        panel(8, "I/O-Druck (PSI)", 12, 24, "percent", [
            ("A", 'rate(node_pressure_io_waiting_seconds_total[5m]) * 100', "mind. eine Aufgabe wartet"),
            ("B", 'rate(node_pressure_io_stalled_seconds_total[5m]) * 100', "alle Aufgaben warten"),
        ], max=100, multi=True, description="PSI: Zeitanteil, in dem mindestens eine Aufgabe auf I/O gewartet hat bzw. alle Aufgaben blockiert waren. Das ist der direkteste Wert für gefühlte Trägheit."),
        panel(9, "Uptime (seit dem letzten Boot)", 0, 32, "dtdurations", [
            ("A", 'time() - node_boot_time_seconds', "seit Boot"),
        ], width=24, description="Zeit seit dem letzten Boot. Ein Ruecksprung auf 0 markiert einen Reboot; die Luecke davor zeigt, wie lange der Host weg war."),
        panel(10, "CPU-Drosselung je Workspace", 0, 40, "percent", [
            ("A", f'100 * rate(container_cpu_cfs_throttled_periods_total{CONTAINER}[5m]) / '
                  f'rate(container_cpu_cfs_periods_total{CONTAINER}[5m])', "{{name}}"),
        ], max=100, multi=True, description="Anteil der 100-ms-Perioden, in denen ein Workspace sein CPU-Limit aufgebraucht hatte. Hohe Werte erklaeren traege Kernel-Starts, obwohl die Server-CPU niedrig aussieht."),
        panel(11, "Arbeitsspeicher je Workspace (% des Limits)", 12, 40, "percent", [
            ("A", f'100 * container_memory_working_set_bytes{CONTAINER} / '
                  f'(container_spec_memory_limit_bytes{CONTAINER} > 0)', "{{name}}"),
        ], max=100, multi=True, description="Working Set jedes Workspace-Containers in Prozent seines konfigurierten Speicherlimits."),
        panel(12, "CPU je Workspace", 0, 48, "short", [
            ("A", f'rate(container_cpu_usage_seconds_total{CPU}[5m])', "{{name}}"),
        ], width=24, max=2, decimals=2, multi=True, description="Verbrauchte CPU-Kerne je Workspace. Das Limit sind 2 Kerne; 1.0 heisst ein voll ausgelasteter Kern."),
        panel(13, "Provisioner: Warteschlange und Build-Dauer", 0, 56, "s", [
            ("A", 'histogram_quantile(0.95, sum by (le) (rate(coderd_provisioner_job_queue_wait_seconds_bucket{job="coder", job_type="workspace_build"}[5m])))', "Warteschlange p95"),
            ("B", 'histogram_quantile(0.95, sum by (le) (rate(coderd_provisionerd_workspace_build_timings_seconds_bucket{job="coder"}[5m])))', "Build-Dauer p95"),
        ], multi=True, description="95. Perzentil der Wartezeit und der Build-Dauer in den letzten fünf Minuten. Ohne messbaren Zähleranstieg bleibt die Linie leer. Steigt die Wartezeit, prüfe, ob alle Daemons belegt sind."),
        panel(14, "Provisioner: laufende Jobs", 12, 56, "short", [
            ("A", 'sum(coderd_provisionerd_jobs_current{job="coder"}) or vector(0)', "laufende Jobs"),
            ("B", 'max(coderd_provisionerd_num_daemons{job="coder"})', "Daemons"),
        ], decimals=0, multi=True, description="Laufende Provisioner-Jobs im Vergleich zur Anzahl der konfigurierten Daemons."),
    ],
}

print(json.dumps(dashboard, ensure_ascii=False, indent=2))
