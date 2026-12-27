#!/usr/bin/env bash
# Ночная копия (roles/backup): то, что при поломке бьёт по данным.
#   1. база sqlite, в которую пишут во время копии, восстанавливается целой,
#      и вне репозитория, и внутри него: без живых -wal и -shm рядом;
#   2. сбой любого шага — ненулевой код и уведомление без имён и секретов;
#      в том числе пустой дамп одной обязательной базы и пустое хранилище,
#      а неудачный снимок не подменяет и не вытесняет хорошие; почищенная
#      база — одно спокойное сообщение и удачная копия;
#   3. без заполненного backup.env роль не включает расписание.
# Хранилище restic — временный каталог, docker и ntfy поддельные, root не нужен.
# Без аргументов — все части разом, каждая в своём каталоге; с именем — одна.
set -euo pipefail

if [ $# -eq 0 ]; then
    pids=()
    for part in sqlite sources required restic role; do
        "${BASH_SOURCE[0]}" "$part" & pids+=($!)
    done
    bad=0
    for pid in "${pids[@]}"; do wait "$pid" || bad=1; done
    exit "$bad"
fi
part="$1"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
role="$root/ansible/roles/backup"
image="${ANSIBLE_IMAGE:-vps-dev-ansible}"
tmp=$(mktemp -d)
writers=()
server=""
cleanup() {
    [ -z "${writers[*]:-}" ] || kill "${writers[@]}" 2>/dev/null || true
    [ -z "$server" ] || kill "$server" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT
bad=0
fail() { echo "  ✖ $*"; bad=1; }
finish() { [ "$bad" -eq 0 ] || exit 1; echo "  ✔ $*"; }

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
# Два проекта: у first база остановлена (есть только том), second отдаёт дамп
# из файла dump, сразу текстом pg_restore. Нет файла dump — баз нет вовсе, есть
# dropped — у second пропала база app.
mkdir -p "$tmp/volume/base"
echo 18 > "$tmp/volume/PG_VERSION"
head -c 3000000 /dev/urandom > "$tmp/volume/base/1"
cat > "$tmp/bin/docker" <<EOF
#!/bin/sh
[ ! -f "$tmp/docker-broken" ] || exit 1
[ -f "$tmp/dump" ] || exit 0
case "\$*" in
    *volume=second_db*) echo id ;;
    *volume=*) ;;
    ps*) printf 'id\tpostgres:18\tsecond-db-1\tsecond\tdb\n' ;;
    volume*) printf 'first_db\t$tmp/volume\tfirst\n' ;;
    inspect*) echo true ;;
    *POSTGRES_USER*) printf user ;;
    *psql*) if [ -f "$tmp/dropped" ]; then printf 'other\t100\n'; else printf 'app\t100\n'; fi ;;
    *pg_restore\ -a*) shift 3; exec "\$@" ;;
    *pg_dump\ *) cat "$tmp/dump" ;;
    *pg_dumpall*) echo roles ;;
esac
EOF
printf '#!/bin/sh\nexec cat\n' > "$tmp/bin/pg_restore"
chmod +x "$tmp/bin/docker" "$tmp/bin/pg_restore"

python3 -I - "$tmp" <<'EOF' &
import http.server, sys
tmp = sys.argv[1]
class Ntfy(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        with open(f"{tmp}/sent", "a", encoding="utf-8") as file:
            file.write(f"{self.headers['Title']} {self.headers['Priority']} {body}\n")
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
    "keep": {"daily": 7, "weekly": 4, "monthly": 6}, "keep_failed_days": 7, "check_parts": 1, "reserve_gb": 0,
    "min_size_ratio": 0.5, "min_size_drop_mb": 1, "min_total_mb": 0,
    "roots": [f"{tmp}/home", f"{tmp}/projects"], "extra_paths": [], "exclude": ["node_modules"],
    "exclude_in_repos": ["node_modules"], "exclude_ignored": ["dist"], "ignored_max_mb": 5,
    "postgres_exclude_projects": [], "postgres_exclude_databases": "_test$", "postgres_required_projects": [], "postgres_retry_seconds": 0,
}, open(f"{tmp}/config.json", "w", encoding="utf-8"))
EOF
backup() { PATH="$tmp/bin:$PATH" VPS_DEV_BACKUP_CONFIG="$tmp/config.json" "$role/files/vps-dev-backup" "$@"; }

restic_real() { RESTIC_PASSWORD=password-secret "$tmp/restic-real" --repo "$tmp/repo" --no-cache "$@"; }
restic_real init >/dev/null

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

# ═══ 3. Роль без backup.env ═══════════════════════════════════════════
if [ "$part" = role ]; then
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
apply_role "" > "$tmp/role-none" & p1=$!
apply_role "RESTIC_REPOSITORY=s3:https://x/b
RESTIC_PASSWORD=p" > "$tmp/role-partial" & p2=$!
apply_role "RESTIC_REPOSITORY=s3:https://x/b
RESTIC_PASSWORD=p
AWS_ACCESS_KEY_ID=k
AWS_SECRET_ACCESS_KEY=s" > "$tmp/role-full" & p3=$!
wait "$p1" || fail "роль без backup.env падает"
wait "$p2" || fail "роль с незаполненным backup.env падает"
wait "$p3" || fail "роль с заполненным backup.env падает"
[ ! -s "$tmp/role-none" ] || fail "роль без backup.env включила: $(tr '\n' ' ' < "$tmp/role-none")"
[ ! -s "$tmp/role-partial" ] || fail "роль с незаполненным backup.env включила: $(tr '\n' ' ' < "$tmp/role-partial")"
[ "$(tr '\n' ' ' < "$tmp/role-full")" = "timer marker " ] || fail "роль с ключами расписание не включила"

finish "без заполненного backup.env роль расписание не включает"
fi

# ═══ 1. База под записью ══════════════════════════════════════════════
if [ "$part" = sqlite ]; then
# Каждая транзакция меняет обе таблицы: в целой копии суммы равны. Большой
# порог checkpoint держит свежие записи в WAL: копия одного файла базы их
# потеряла бы. Имена без .db: база узнаётся по заголовку. Вторая — в каталоге,
# который репозиторий игнорирует.
git -c init.defaultBranch=main init -q "$tmp/projects/app"
echo data/ > "$tmp/projects/app/.gitignore"
mkdir "$tmp/projects/app/data"
cat > "$tmp/writer.py" <<'EOF'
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
bases=("$tmp/home/app/live" "$tmp/projects/app/data/live")
writers=()
for base in "${bases[@]}"; do
    python3 -I "$tmp/writer.py" "$base" & writers+=($!)
done
rows=()
for base in "${bases[@]}"; do
    until [ "$(stat -c %s "$base-wal" 2>/dev/null || echo 0)" -gt 1000000 ]; do sleep 0.1; done
    rows+=("$(python3 -I -c 'import sqlite3, sys; print(sqlite3.connect(sys.argv[1]).execute("select count(*) from b").fetchone()[0])' "$base")")
done

backup run > "$tmp/log" 2>&1 || { fail "копия с живой базой не удалась"; cat "$tmp/log"; }
kill -0 "${writers[@]}" 2>/dev/null || fail "запись в базу прервалась во время копии"
kill "${writers[@]}"; wait "${writers[@]}" 2>/dev/null || true; writers=()
backup restore "$tmp" --to "$tmp/back" > "$tmp/log" 2>&1 || { fail "восстановление не прошло"; cat "$tmp/log"; }
[ -z "$(find "$tmp/back" -name 'live-*')" ] || fail "рядом с копией базы лежит живой журнал"
for n in 0 1; do
    python3 -I - "$tmp/back${bases[n]}" "${rows[n]}" <<'EOF' || fail "восстановленная база повреждена или неполная"
import sqlite3, sys
db = sqlite3.connect(f"file:{sys.argv[1]}?mode=rw", uri=True)
assert db.execute("pragma integrity_check").fetchone()[0] == "ok"
a, b = (db.execute(f"select count(*), sum(n) from {t}").fetchone() for t in "ab")
assert a == b and a[0] >= int(sys.argv[2]) > 0, (a, b, sys.argv[2])
EOF
done
[ "$(stat -c %a "$tmp/back$tmp/home/app")" = 750 ] || fail "права каталога базы не вернулись"
[ ! -e "$tmp/sent" ] || fail "удачная копия прислала уведомление"
finish "база sqlite под записью восстанавливается целой"
fi

# ═══ 2. Сбой любого шага ══════════════════════════════════════════════
if [ "$part" = sources ]; then
head -c 1000000 /dev/urandom > "$tmp/home/app/files"  # починка репозитория не должна выглядеть пропажей файлов
python3 -I -c 'import sqlite3, sys; sqlite3.connect(sys.argv[1]).execute("create table a(n)")' "$tmp/home/app/base"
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
# Скопирован файлами: копия полная и удачная, но сказать надо.
: > "$tmp/sent"
if backup run > "$tmp/log" 2>&1; then fail "повреждённый репозиторий: код возврата 0"; fi
grep -q "репозиторий" "$tmp/sent" || fail "повреждённый репозиторий: нет уведомления"
cp -R "$tmp/objects/." "$tmp/projects/private/.git/objects/"

setting reserve_gb 1000000
broken "нет места" "мало места"
setting reserve_gb 0

setting postgres_required_projects '["private"]'
broken "обязательная база погашена" "базы проектов"
setting postgres_required_projects '[]'

backup run > "$tmp/log" 2>&1 || { fail "после починки копия не проходит"; cat "$tmp/log"; }
finish "сбой любого источника даёт ненулевой код и уведомление"
fi

if [ "$part" = restic ]; then
head -c 5000000 /dev/urandom > "$tmp/home/app/big"
backup run > "$tmp/log" 2>&1 || { fail "обычная копия не проходит"; cat "$tmp/log"; }
rm "$tmp/home/app/big"
broken "данные пропали" "слишком маленькая"
backup accept >/dev/null

for step in "cat хранилище" "backup restic" "tag restic" "forget старых" "check целостности"; do
    echo "${step% *}" > "$tmp/restic-broken"
    rm -f "$tmp/state/last-check"
    broken "restic ${step% *}" "${step#* }"
done
rm "$tmp/restic-broken"

sed -i 's/^RESTIC_PASSWORD=.*/RESTIC_PASSWORD=/' "$tmp/backup.env"
broken "пустой файл ключей" "не заполнен"
finish "сбой любой команды restic даёт ненулевой код и уведомление"
fi

if [ "$part" = required ]; then
# Одна обязательная база остановлена и копируется томом — вторую это не прячет.
setting postgres_required_projects '["first", "second"]'
dump() { # dump <байт данных>: три таблицы, у каждой служебная запись с длинным списком столбцов
    local table
    for table in a b c; do
        printf -- '-- Data for Name: %s; Type: TABLE DATA\n\nCOPY public.%s (%0500d) FROM stdin;\n' "$table" "$table" 0
        head -c "$(($1 / 300 * 99))" /dev/zero | tr '\0' x | fold -w 99
        printf '\n\\.\n\n'
    done > "$tmp/dump"
    echo '-- PostgreSQL database dump complete' >> "$tmp/dump"
}
dump 9000
echo good > "$tmp/home/app/note"
backup run > "$tmp/log" 2>&1 || { fail "копия с остановленной базой не проходит"; cat "$tmp/log"; }
grep -q "$tmp/volume/base/1" < <(restic_real ls latest) || fail "тома остановленной базы нет в снимке"
hold=$(restic_real snapshots --json --tag vps-dev-backup | python3 -I -c 'import json, sys; print(json.load(sys.stdin)[-1]["id"])')
dump 0
echo bad > "$tmp/home/app/note"
broken "дамп опустел" "слишком маленькая"
broken "дамп пуст и на следующую ночь" "слишком маленькая"
backup restore "$tmp/home/app/note" --to "$tmp/note" >/dev/null 2>&1 || true
[ "$(cat "$tmp/note$tmp/home/app/note")" = good ] || fail "restore взял неудачный снимок"
restic_real cat snapshot "$hold" >/dev/null 2>&1 || fail "неудачный снимок вытеснил хороший"
backup accept >/dev/null
backup run > "$tmp/log" 2>&1 || { fail "принятый размер не принят"; cat "$tmp/log"; }

good() { # good <что случилось> <сколько сообщений>
    : > "$tmp/sent"
    rm -f "$tmp/state/last-success"
    backup run > "$tmp/log" 2>&1 || { fail "$1: копия неудачная"; cat "$tmp/log"; }
    [ -e "$tmp/state/last-success" ] || fail "$1: не отмечена удачной"
    [ "$(wc -l < "$tmp/sent")" -eq "$2" ] || { fail "$1: сообщений не $2"; cat "$tmp/sent"; }
    restic_real snapshots --json | python3 -I -c 'import json, sys; sys.exit(json.load(sys.stdin)[-1]["tags"] != ["vps-dev-backup"])' ||
        fail "$1: снимок помечен неудачным"
}
dump 6000000
good "база выросла" 0
dump 2000000
echo forget > "$tmp/restic-broken"
broken "база почищена, а хранилище сломано" "high.*старых снимков"
rm "$tmp/restic-broken"
url=$(cat "$tmp/notify.env")
echo "BACKUP_NTFY_URL=http://127.0.0.1:1/topic-secret" > "$tmp/notify.env"
good "база почищена, ntfy недоступен" 0
echo "$url" > "$tmp/notify.env"
good "база почищена, ntfy снова доступен" 1
grep -q "None.*база app проекта second — было 5,7 МБ, стало 1,9 МБ" "$tmp/sent" || { fail "база почищена: не то сообщение"; cat "$tmp/sent"; }
good "почищенная база на следующую ночь" 0
dump 960000
good "потеря меньше порога" 0
touch "$tmp/dropped"
broken "база исчезла" "high.*слишком маленькая"
broken "базы нет и на следующую ночь" "high.*слишком маленькая"
rm "$tmp/dropped" "$tmp/dump"
setting postgres_required_projects '[]'

mv "$tmp/repo" "$tmp/repo-away"; mkdir "$tmp/repo"
broken "пустое хранилище" "нет копий"
[ -z "$(ls "$tmp/repo")" ] || fail "ночной запуск завёл новое хранилище"
rm -r "$tmp/repo"; mv "$tmp/repo-away" "$tmp/repo"
finish "пустой дамп, пустое хранилище и неудачный снимок не проходят молча"
fi
