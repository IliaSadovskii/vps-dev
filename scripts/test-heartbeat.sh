#!/usr/bin/env bash
# Как часто heartbeat повторяет предупреждение о томе с данными: раз в шесть
# часов, пока беда та же; после восстановления — снова сразу. О корне — каждый
# проход. Ночная копия: молчит, пока расписание не включено; пропуск — беда. Скрипт — из шаблона роли; df, mountpoint, systemctl и curl поддельные.
set -euo pipefail

role="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/heartbeat"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

docker run --rm --network none -v "$role:/role:ro" "${ANSIBLE_IMAGE:-vps-dev-ansible}" python3 -c '
import shlex, sys, yaml
from jinja2 import Environment, StrictUndefined
env = Environment(undefined=StrictUndefined, trim_blocks=True)
env.filters["quote"] = shlex.quote
values = yaml.safe_load(open("/role/defaults/main.yml"))
values.update(ntfy_topic="fixture", inventory_hostname="host", heartbeat_data_mounts=["/data"],
              heartbeat_state_dir=sys.argv[1], heartbeat_backup_dir=sys.argv[2])
print(env.from_string(open("/role/templates/heartbeat.sh.j2").read()).render(**values))
' "$tmp/state" "$tmp/backup" > "$tmp/heartbeat"

# Занятость корня и тома — в файлах root и data; нет файла data — не смонтирован.
cat > "$tmp/bin/df" <<EOF
#!/bin/sh
echo Use%
case "\$2" in /) cat "$tmp/root" ;; *) cat "$tmp/data" ;; esac
EOF
printf '#!/bin/sh\n[ -f "%s" ]\n' "$tmp/data" > "$tmp/bin/mountpoint"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/systemctl"
cat > "$tmp/bin/curl" <<EOF
#!/bin/sh
[ -f "$tmp/offline" ] && exit 7
while [ \$# -gt 0 ]; do [ "\$1" = -d ] && echo "\$2" >> "$tmp/sent"; shift; done
EOF
chmod +x "$tmp/bin/"*

bad=0
beat() { # beat <сколько уведомлений ждём> <что проверяем>
    : > "$tmp/sent"
    PATH="$tmp/bin:$PATH" bash "$tmp/heartbeat" 2>/dev/null || true
    # Своя машина может ждать перезагрузки — это другая беда.
    local got
    got=$(grep -cE 'том|диске|копии' "$tmp/sent" || true)
    [ "$got" = "$1" ] || { echo "  ✖ $2: ждали $1, отправлено $got"; bad=1; }
}

echo 50% > "$tmp/root"; echo 85% > "$tmp/data"
beat 0 "свободно ровно 15%"
echo 86% > "$tmp/data"
: > "$tmp/offline"
beat 0 "ntfy недоступен"
rm "$tmp/offline"
beat 1 "недоставленное повторяется"
beat 0 "повтор раньше шести часов"
touch -d '7 hours ago' "$tmp/state/"*
beat 1 "повтор через шесть часов"
echo 50% > "$tmp/data"
beat 0 "место появилось"
echo 90% > "$tmp/data"
beat 1 "снова мало после восстановления"
rm "$tmp/data"
beat 1 "том отвалился — другая беда"
beat 0 "повтор про отвалившийся том"
echo 95% > "$tmp/root"
beat 1 "корень"
beat 1 "корень — каждый проход"

echo 50% > "$tmp/root"; echo 50% > "$tmp/data"
beat 0 "копия не настроена"
mkdir "$tmp/backup"; touch "$tmp/backup/enabled"
beat 0 "расписание копии только что включено"
touch -d '31 hours ago' "$tmp/backup/enabled"
beat 1 "ни одной удачной копии"
touch "$tmp/backup/last-success"
beat 0 "копия удалась"
touch -d '31 hours ago' "$tmp/backup/last-success"
beat 1 "ночь пропущена"
beat 0 "повтор про пропущенную ночь"
rm "$tmp/state/backup"
touch -d 'next month' "$tmp/backup/last-success"
beat 1 "отметка из будущего — не удача"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ том с данными: порог 15%, повтор раз в шесть часов, корень — как прежде; пропуск копии виден"
