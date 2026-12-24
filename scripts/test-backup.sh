#!/usr/bin/env bash
# Ночная копия (roles/backup): то, что при поломке бьёт по данным.
#   1. база sqlite, в которую пишут во время копии, восстанавливается целой;
#   2. сбой любого шага — ненулевой код и уведомление без имён и секретов;
#   3. без заполненного backup.env роль не включает расписание.
# Хранилище restic — временный каталог, docker и ntfy поддельные, root не нужен.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
role="$root/ansible/roles/backup"
image="${ANSIBLE_IMAGE:-vps-dev-ansible}"
tmp=$(mktemp -d)
writer=""
server=""
cleanup() {
    [ -z "$writer" ] || kill "$writer" 2>/dev/null || true
    [ -z "$server" ] || kill "$server" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT
bad=0
fail() { echo "  ✖ $*"; bad=1; }

# Та же версия restic, что ставит роль, — из её образа: программа статическая.
version=$(sed -n 's/^backup_restic_version: "\(.*\)"/\1/p' "$role/defaults/main.yml")
box=$(docker create "restic/restic:$version")
docker cp -q "$box:/usr/bin/restic" "$tmp/restic-real"
docker rm "$box" >/dev/null
# Команда restic, названная в файле restic-broken, не выполняется.
cat > "$tmp/restic" <<EOF
#!/bin/sh
[ "\$(cat "$tmp/restic-broken" 2>/dev/null)" != "\$1" ] || exit 1
exec "$tmp/restic-real" "\$@"
EOF
chmod +x "$tmp/restic"

mkdir -p "$tmp/bin" "$tmp/home/app" "$tmp/projects" "$tmp/state"
chmod 750 "$tmp/home/app"
cat > "$tmp/bin/docker" <<EOF
#!/bin/sh
[ ! -f "$tmp/docker-broken" ]
EOF
chmod +x "$tmp/bin/docker"

python3 -I - "$tmp" <<'EOF' &
import http.server, sys
tmp = sys.argv[1]
class Ntfy(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        with open(f"{tmp}/sent", "a", encoding="utf-8") as file:
            file.write(f"{self.headers['Title']} {body}\n")
        self.send_response(200)
        self.end_headers()
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(("127.0.0.1", 0), Ntfy)
with open(f"{tmp}/port", "w", encoding="utf-8") as file:
    file.write(f"{server.server_port}\n")
server.serve_forever()
EOF
server=$!
until [ -s "$tmp/port" ]; do sleep 0.1; done

echo "BACKUP_NTFY_URL=http://127.0.0.1:$(cat "$tmp/port")/topic-secret" > "$tmp/notify.env"
printf 'RESTIC_REPOSITORY=%s/repo\nRESTIC_PASSWORD=password-secret\n' "$tmp" > "$tmp/backup.env"
python3 -I - "$tmp" <<'EOF'
import json, sys
tmp = sys.argv[1]
json.dump({
    "host": "host", "home": f"{tmp}/home", "restic": f"{tmp}/restic", "bucket": "b",
    "state_dir": f"{tmp}/state", "env_file": f"{tmp}/backup.env", "notify_file": f"{tmp}/notify.env",
    "keep": {"daily": 7, "weekly": 4, "monthly": 6}, "check_parts": 1, "reserve_gb": 0,
    "min_size_ratio": 0.5, "min_size_drop_mb": 1, "min_total_mb": 0,
    "roots": [f"{tmp}/home", f"{tmp}/projects"], "extra_paths": [], "exclude": ["node_modules"],
    "exclude_in_repos": ["node_modules"], "exclude_ignored": ["dist"], "ignored_max_mb": 5,
    "postgres_exclude_projects": [], "postgres_exclude_databases": "_test$", "postgres_required_projects": [], "postgres_retry_seconds": 0,
}, open(f"{tmp}/config.json", "w", encoding="utf-8"))
EOF
backup() { PATH="$tmp/bin:$PATH" VPS_DEV_BACKUP_CONFIG="$tmp/config.json" "$role/files/vps-dev-backup" "$@"; }

# ═══ 3. Роль без backup.env ═══════════════════════════════════════════
# Роль целиком, кроме загрузки restic, в одноразовом контейнере; systemctl
# записывает, что ему велели.
apply_role() { # apply_role <содержимое backup.env или пусто>
    docker run --rm --network none --user 0:0 -v "$root/ansible/roles/backup:/roles/backup:ro" \
        -e ENV_TEXT="$1" -e ANSIBLE_ROLES_PATH=/roles -e ANSIBLE_LOCAL_TEMP=/tmp/a "$image" sh -c '
set -e
mkdir -p /etc/vps-dev /etc/systemd/system /usr/local/bin
[ -z "$ENV_TEXT" ] || printf "%s\n" "$ENV_TEXT" > /etc/vps-dev/backup.env
cat > /usr/bin/systemctl <<"S"
#!/bin/sh
echo "$*" >> /tmp/calls
case "$*" in *show*) echo LoadState=loaded; echo ActiveState=inactive;; *is-enabled*) echo disabled; exit 1;; esac
S
chmod +x /usr/bin/systemctl; : > /tmp/calls
[ -e /usr/bin/python3 ] || ln -s "$(command -v python3)" /usr/bin/python3
cat > /tmp/play.yml <<"P"
- hosts: localhost
  connection: local
  gather_facts: false
  vars: {base_deploy_user: dev, base_projects_dir: /projects, ansible_architecture: x86_64, ntfy_topic: fixture}
  roles: [backup]
P
ansible-playbook -i localhost, --skip-tags backup_restic /tmp/play.yml > /tmp/log 2>&1 || { cat /tmp/log >&2; exit 1; }
test -x /usr/local/bin/vps-dev-backup && test -f /etc/systemd/system/vps-dev-backup.timer
grep -qE "(enable|start).*vps-dev-backup" /tmp/calls && echo timer || true
[ ! -e /var/lib/vps-dev/backup/enabled ] || echo marker
'
}
# Прогоны независимы от остального — разом, в фоне; итог — в конце.
apply_role "" > "$tmp/role-none" & p1=$!
apply_role "RESTIC_REPOSITORY=s3:https://x/b
RESTIC_PASSWORD=p" > "$tmp/role-partial" & p2=$!
apply_role "RESTIC_REPOSITORY=s3:https://x/b
RESTIC_PASSWORD=p
AWS_ACCESS_KEY_ID=k
AWS_SECRET_ACCESS_KEY=s" > "$tmp/role-full" & p3=$!

# ═══ 1. База под записью ══════════════════════════════════════════════
# Каждая транзакция меняет обе таблицы: в целой копии суммы равны. Большой
# порог checkpoint держит свежие записи в WAL: копия одного файла базы их
# потеряла бы.
python3 -I - "$tmp/home/app/live.db" <<'EOF' &
import sqlite3, sys, time
db = sqlite3.connect(sys.argv[1], isolation_level=None)
db.execute("pragma journal_mode=wal")
db.execute("pragma wal_autocheckpoint=50000")
db.execute("create table a(n integer, pad blob)")
db.execute("create table b(n integer, pad blob)")
n = 0
while True:
    n += 1
    db.execute("begin")
    db.execute("insert into a values(?, randomblob(2000))", (n,))
    db.execute("insert into b values(?, randomblob(2000))", (n,))
    db.execute("commit")
    time.sleep(0.001)
EOF
writer=$!
until [ "$(stat -c %s "$tmp/home/app/live.db-wal" 2>/dev/null || echo 0)" -gt 1000000 ]; do sleep 0.1; done
rows=$(python3 -I -c 'import sqlite3, sys; print(sqlite3.connect(sys.argv[1]).execute("select count(*) from b").fetchone()[0])' \
    "$tmp/home/app/live.db")

backup run > "$tmp/log" 2>&1 || { fail "копия с живой базой не удалась"; cat "$tmp/log"; }
kill -0 "$writer" 2>/dev/null || fail "запись в базу прервалась во время копии"
kill "$writer"; wait "$writer" 2>/dev/null || true; writer=""
backup restore "$tmp/home/app" --to "$tmp/back" > "$tmp/log" 2>&1 || { fail "восстановление не прошло"; cat "$tmp/log"; }
python3 -I - "$tmp/back$tmp/home/app/live.db" "$rows" <<'EOF' || fail "восстановленная база повреждена или неполная"
import sqlite3, sys
db = sqlite3.connect(f"file:{sys.argv[1]}?mode=rw", uri=True)
assert db.execute("pragma integrity_check").fetchone()[0] == "ok"
a, b = (db.execute(f"select count(*), sum(n) from {t}").fetchone() for t in "ab")
assert a == b and a[0] >= int(sys.argv[2]) > 0, (a, b, sys.argv[2])
EOF
[ "$(stat -c %a "$tmp/back$tmp/home/app")" = 750 ] || fail "права каталога базы не вернулись"
[ ! -e "$tmp/sent" ] || fail "удачная копия прислала уведомление"
[ "$bad" -eq 0 ] && echo "  ✔ база sqlite под записью восстанавливается целой"

# ═══ 2. Сбой любого шага ══════════════════════════════════════════════
broken() { # broken <что ломаем> <слово, которое должно быть в уведомлении>
    local code=0
    : > "$tmp/sent"
    rm -f "$tmp/state/last-success"
    backup run > "$tmp/log" 2>&1 || code=$?
    [ "$code" -ne 0 ] || fail "$1: код возврата 0"
    grep -q "$2" "$tmp/sent" || { fail "$1: нет уведомления со словом «$2»"; cat "$tmp/sent" "$tmp/log"; }
    if grep -qE "secret|$tmp|private" "$tmp/sent"; then fail "$1: в уведомлении имя файла или секрет"; fi
    [ ! -e "$tmp/state/last-success" ] || fail "$1: отмечена удачной"
    [ ! -e "$tmp/state/work" ] || fail "$1: временные файлы не убраны"
}
setting() { # setting <ключ> <значение JSON>
    python3 -I -c 'import json, sys
path, key, value = sys.argv[1:]
config = json.load(open(path)); config[key] = json.loads(value); json.dump(config, open(path, "w"))' \
        "$tmp/config.json" "$1" "$2"
}

setting exclude "[\"$tmp/state\"]"
broken "рабочая часть исключена" "снимок неполный"
setting exclude '["node_modules"]'

setting roots "[\"$tmp/home\", \"$tmp/projects\", \"$tmp/private\"]"
broken "каталог переименован" "не найден"
setting roots "[\"$tmp/home\", \"$tmp/projects\"]"

touch "$tmp/docker-broken"
broken "дамп базы" "базы проектов"
rm "$tmp/docker-broken"

{ printf 'SQLite format 3\0'; head -c 5000 /dev/zero | tr '\0' x; } > "$tmp/home/app/private.db"
broken "повреждённая sqlite" "базы sqlite"
rm "$tmp/home/app/private.db"

git -c init.defaultBranch=main init -q "$tmp/projects/private"
git -C "$tmp/projects/private" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m one
cp -R "$tmp/projects/private/.git/objects" "$tmp/objects"
find "$tmp/projects/private/.git/objects" -type f -delete
broken "повреждённый репозиторий" "репозитории\|незакоммиченное"
cp -R "$tmp/objects/." "$tmp/projects/private/.git/objects/"

setting reserve_gb 1000000
broken "нет места" "мало места"
setting reserve_gb 0

setting postgres_required_projects '["private"]'
broken "обязательная база погашена" "базы проектов"
setting postgres_required_projects '[]'

head -c 5000000 /dev/urandom > "$tmp/home/app/big"
backup run > "$tmp/log" 2>&1 || { fail "после починки копия не проходит"; cat "$tmp/log"; }
rm "$tmp/home/app/big"
broken "данные пропали" "слишком маленькая"

for step in "cat хранилище" "backup restic" "forget старых" "check целостности"; do
    echo "${step% *}" > "$tmp/restic-broken"
    rm -f "$tmp/state/last-check"
    broken "restic ${step% *}" "${step#* }"
done
rm "$tmp/restic-broken"

sed -i 's/^RESTIC_PASSWORD=.*/RESTIC_PASSWORD=/' "$tmp/backup.env"
broken "пустой файл ключей" "не заполнен"
[ "$bad" -eq 0 ] && echo "  ✔ сбой каждого шага даёт ненулевой код и уведомление"

# ═══ 3. Роль без backup.env: итог ═════════════════════════════════════
wait "$p1" || fail "роль без backup.env падает"
wait "$p2" || fail "роль с незаполненным backup.env падает"
wait "$p3" || fail "роль с заполненным backup.env падает"
[ ! -s "$tmp/role-none" ] || fail "роль без backup.env включила: $(tr '\n' ' ' < "$tmp/role-none")"
[ ! -s "$tmp/role-partial" ] || fail "роль с незаполненным backup.env включила: $(tr '\n' ' ' < "$tmp/role-partial")"
[ "$(tr '\n' ' ' < "$tmp/role-full")" = "timer marker " ] || fail "роль с ключами расписание не включила"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ без заполненного backup.env роль расписание не включает"
