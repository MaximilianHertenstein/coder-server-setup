#!/bin/bash
# Setup und Reset müssen dieselben Volumes wie der effektive Compose-Stack treffen.
check_coder_project() {
  docker compose config --format json | jq -e '
    .name == "coder" and
    (.volumes as $v | all("postgres_data", "grafana_data", "prometheus_data";
        $v[.].name == ("coder_" + .) and $v[.].external != true))' > /dev/null || {
    echo "Fehler: Compose-Projekt oder Daten-Volumes weichen vom Coder-Setup ab. Compose-Konfiguration und Umgebung prüfen." >&2
    return 1
  }
}

# Ein Name ohne Labels ist kein Erstlauf, eine umbenannte Kopie mit
# gleichen Labels kein Löschziel. Fehlende Volumes sind beim Erstlauf normal.
coder_data_volumes() {
  docker volume ls --format '{{.Name}}\t{{.Label "com.docker.compose.project"}}\t{{.Label "com.docker.compose.volume"}}' |
    awk -F '\t' '
      $1 ~ /^coder_(postgres|grafana|prometheus)_data$/ ||
      ($2 == "coder" && $3 ~ /^(postgres|grafana|prometheus)_data$/) {
        if (NF != 3 || $2 != "coder" || $1 != "coder_" $3 || seen[$1]++) {
          print "Fehler: Volume-Name und Compose-Labels nicht eindeutig: " $1 > "/dev/stderr"
          exit 1
        }
        print $1
      }' | LC_ALL=C sort
}
