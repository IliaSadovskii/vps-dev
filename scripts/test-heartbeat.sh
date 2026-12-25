#!/usr/bin/env bash
# Как часто heartbeat повторяет уведомления: о новой беде — сразу, о длящейся —
# раз в час, о томе с данными и ночной копии — раз в шесть часов, о перезагрузке —
# отдельно, спокойно и раз в трое суток; короткий перезапуск Docker молчит. Скрипт —
# из шаблона роли; df, mountpoint, systemctl и curl поддельные.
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
              heartbeat_state_dir=sys.argv[1], heartbeat_backup_dir=sys.argv[2],
              heartbeat_reboot_file=sys.argv[3])
print(env.from_string(open("/role/templates/heartbeat.sh.j2").read()).render(**values))
' "$tmp/state" "$tmp/backup" "$tmp/reboot-required" > "$tmp/heartbeat"

# Занятость корня и тома — в файлах root и data; нет файла data — не смонтирован.
cat > "$tmp/bin/df" <<EOF
#!/bin/sh
echo Use%
case "\$2" in /) cat "$tmp/root" ;; *) cat "$tmp/data" ;; esac
EOF
printf '#!/bin/sh\n[ -f "%s" ]\n' "$tmp/data" > "$tmp/bin/mountpoint"
# Лежащая служба — файл down-<имя>.
cat > "$tmp/bin/systemctl" <<EOF
#!/bin/sh
[ ! -f "$tmp/down-\$3" ]
EOF
cat > "$tmp/bin/curl" <<EOF
#!/bin/sh
[ -f "$tmp/offline" ] && exit 7
line=
while [ \$# -gt 0 ]; do case "\$1" in -H|-d) line="\$line|\$2"; shift ;; esac; shift; done
echo "\$line" >> "$tmp/sent"
EOF
chmod +x "$tmp/bin/"*

bad=0
beat() { # beat <сколько уведомлений ждём> <что проверяем> [что должно быть в тексте]
    : > "$tmp/sent"
    PATH="$tmp/bin:$PATH" bash "$tmp/heartbeat" 2>/dev/null || true
    local got
    got=$(wc -l < "$tmp/sent")
    [ "$got" = "$1" ] || { echo "  ✖ $2: ждали $1, отправлено $got"; bad=1; }
    [ -z "${3:-}" ] || grep -qE "$3" "$tmp/sent" || { echo "  ✖ $2: нет «$3»: $(cat "$tmp/sent")"; bad=1; }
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
beat 1 "корень — новая беда, пока длится другая" 'Priority: high.*\|на диске осталось 5%; $'
beat 0 "корень — повтор раньше часа"
touch -d '61 minutes ago' "$tmp/state/root"
beat 1 "корень — повтор через час"
echo 50% > "$tmp/root"; echo 50% > "$tmp/data"
beat 0 "корень освободили"
echo 95% > "$tmp/root"
beat 1 "корень — снова после восстановления"
echo 50% > "$tmp/root"

touch "$tmp/down-docker"
beat 0 "Docker перезапускается"
rm "$tmp/down-docker"
beat 0 "Docker поднялся"
touch "$tmp/down-docker"
beat 0 "следующий перезапуск Docker"
beat 1 "Docker лежит второй прогон" 'docker не работает'
beat 0 "Docker — повтор раньше часа"
touch "$tmp/down-tailscaled"
beat 1 "Tailscale — сразу, без Docker" '\|tailscaled не работает; $'
touch -d '61 minutes ago' "$tmp/state/"down-*
beat 1 "службы — повтор через час" 'docker не работает; tailscaled не работает'
rm "$tmp/down-docker" "$tmp/down-tailscaled"
beat 0 "службы поднялись"

touch "$tmp/reboot-required"
beat 1 "перезагрузка" 'обновления ждут.*Priority: default.*Не срочно'
grep -q беда "$tmp/sent" && { echo "  ✖ перезагрузка названа бедой"; bad=1; }
touch -d '71 hours ago' "$tmp/state/reboot"
beat 0 "перезагрузка — повтор раньше трёх суток"
touch -d '73 hours ago' "$tmp/state/reboot"
echo 95% > "$tmp/root"
beat 2 "перезагрузка через трое суток и беда — два сообщения" 'Priority: default'
rm "$tmp/reboot-required"
echo 50% > "$tmp/root"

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
echo "  ✔ беда — сразу и раз в час, том и копия — раз в шесть часов, перезагрузка — раз в трое суток, перезапуск Docker молчит"
