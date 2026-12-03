#!/usr/bin/env bash
# Примеры решений сторожа guard-destructive-db: код выхода, папка, команда.
# Сторож держится на регулярных выражениях, и правка легко откроет лишнее.
# Файл ценных данных и папки-образцы с compose-файлом — свои, временные:
# настоящий /etc/vps-dev/valuable-data.conf не читается. Имена проектов —
# нейтральные: proj-valuable, proj-valuable-a и -b и proj-keep — ценные данные,
# proj-work — рабочая копия с окружением тестов, остальное — рабочие места.
# Папок /projects/… из примеров может не быть вовсе (CI) — решение по ним
# даёт имя папки, от содержимого оно не зависит.
set -euo pipefail

guard="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/guard-destructive-db"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Как файл ценных данных машины: compose-проект в строке, после него — пояснение.
conf="$tmp/valuable.conf"
cat > "$conf" <<'EOF'
# ценные данные: compose-проект, после него — пояснение
proj-valuable
proj-valuable-a
proj-valuable-b
proj-keep   общая база
EOF
: > "$tmp/empty.conf"
echo 'proj.valuable' > "$tmp/broken.conf"

work=/projects/proj-work                # рабочая копия: проект proj-work, окружение тестов
work_b=/projects/.stands/proj-work-b    # её копия: проект proj-work-b, окружение тестов
place=/projects/.stands/proj-work-board-speed-341   # рабочее место задачи
keep=/projects/proj-keep                # папка проекта с ценными данными
other=/projects/vps-dev
# Копия proj-keep под другим именем: проект выдаёт name: её compose-файла.
copy="$tmp/keep-t16"
mkdir -p "$copy/app"
printf 'name: proj-keep\nservices: {}\n' > "$copy/compose.yaml"
# Папка, где проект proj-valuable назван в .env.
envdir="$tmp/valuable"
mkdir -p "$envdir"
printf 'APP_ENV=local\nCOMPOSE_PROJECT_NAME=proj-valuable\n' > "$envdir/.env"
# Обычное рабочее место задачи со своим compose-файлом.
task="$tmp/zadacha"
mkdir -p "$task"
printf 'name: zadacha\nservices: {}\n' > "$task/compose.yaml"

# Реестр портов (как /var/lib/vps-dev/ports): блок proj-keep с портами
# ценных баз, блок proj-work — не из файла ценных данных.
ports="$tmp/ports"
mkdir -p "$ports"
cat > "$ports/proj-keep.env" <<'EOF'
BASE_PORT=8100
APP_PORT=8100   # Консоль
FORWARD_DB_PORT=8105
SHARED_DB_PORT=8106   # Общая база
EOF
cat > "$ports/proj-work.env" <<'EOF'
BASE_PORT=8090
FORWARD_DB_PORT=8095     # PostgreSQL
EOF
ports_dir=$ports

bad=0
count=0

# check <код> <папка> <команда> [файл ценных данных]
check() {
    local want=$1 cwd=$2 cmd=$3 list=${4:-$conf} got=0 out
    count=$((count + 1))
    out=$(jq -n --arg cwd "$cwd" --arg cmd "$cmd" '{cwd: $cwd, tool_input: {command: $cmd}}' \
        | VPS_DEV_VALUABLE_DATA="$list" GUARD_DESTRUCTIVE_DB_PORTS="$ports_dir" "$guard" 2>&1 >/dev/null) || got=$?
    if [ "$got" != "$want" ]; then
        echo "  ✖ ждали $want, вышло $got: ($cwd) $cmd"
        bad=1
    fi
    last=$out
}

# raw <код> <вход>: вход хука как есть — для сбоев разбора. PATH_FOR_GUARD —
# запуск с урезанным PATH.
raw() {
    local want=$1 got=0 out
    count=$((count + 1))
    out=$(printf '%s' "$2" \
        | PATH="${PATH_FOR_GUARD:-$PATH}" VPS_DEV_VALUABLE_DATA="$conf" GUARD_DESTRUCTIVE_DB_PORTS="$ports_dir" "$guard" 2>&1 >/dev/null) || got=$?
    if [ "$got" != "$want" ]; then
        echo "  ✖ ждали $want, вышло $got: вход «$2»"
        bad=1
    fi
    last=$out
}

# says <слова>: что должно быть в тексте последнего отказа
says() {
    if ! grep -qF -- "$1" <<<"$last"; then
        echo "  ✖ в отказе нет «$1»: $last"
        bad=1
    fi
}

# ═══ Разрешено: всё, что не задевает ценные данные ═════════════════════════

check 0 "$other" "ls"
check 0 "$work" "make clean-test"

# Тома и рабочие места задач — прежде «запрещено»
check 0 "$work" "docker compose down -v"
check 0 "$work_b" "docker compose down --volumes --remove-orphans"
check 0 "$place" "docker compose down -v"
check 0 "$other" "docker compose -p proj-work-board341 down -v"
check 0 "$other" "docker compose --project-name=proj-work-dictionary-341 down -v"
check 0 "$other" "ports run stand -- docker compose down -v"
check 0 "$other" "cd $place && docker compose down -v --remove-orphans"
check 0 "$task" "docker compose down -v"
check 0 "$work" "docker volume rm x"
check 0 "$other" "docker volume rm proj-work-board341_postgres-data proj-work-board341_redis-data proj-work-price341_garage-data"
check 0 "$other" "docker compose -p proj-work-board341 down -v && docker compose -p proj-work-price341 down -v"
# Рабочее место proj-keep-t16 — не proj-keep: имя проекта сверяется точно
check 0 "$other" "ports run proj-keep-t16 -- docker compose down -v"
check 0 "$other" "docker compose -p proj-valuable-probe down -v"
# Уборка без именованных томов
check 0 "$other" "docker volume prune -f"
check 0 "$other" "docker system prune -f"
check 0 "$other" "docker system prune -af --volumes"

# Базы — прежде «запрещено» всё, кроме узкого списка тестовых баз
check 0 "$other" "docker exec proj-work-postgres-1 psql -U app -d app_owner -c 'DROP DATABASE bench'"
check 0 "$other" "docker exec proj-work-b-postgres-1 psql -U app -c 'drop database if exists \"app_test_x\" with (force);'"
check 0 "$other" "docker exec -i proj-work-b-postgres-1 dropdb -U app --if-exists app_volume"
check 0 "$work" "docker compose exec -T postgres dropdb -U app app_test_server_test_1_agency_ab12"
check 0 "$work_b" "docker compose exec postgres psql -U app -c \"drop database agency_0123456789abcdef0123456789abcdef\""
check 0 "$work" "docker compose exec postgres psql -U app -c 'DROP DATABASE app_owner'"
check 0 "$work" "docker compose exec postgres psql -U app -c \"DROP DATABASE \\\"app\\\"\""
check 0 "$work" "docker compose exec postgres dropdb app"
check 0 "$other" "docker exec proj-work-postgres-1 dropdb -U app app_owner"
check 0 "$work" "D=app; docker compose exec postgres psql -c \"drop database \$D\""
check 0 "$other" "docker exec proj-work-postgres-1 psql -U app -d app_owner -c 'TRUNCATE users'"
check 0 "$work" "docker compose exec postgres psql -d app -c 'DROP OWNED BY app'"
check 0 "$work" "docker compose exec -T postgres pg_restore --clean -d app /tmp/dump"
check 0 "$work" "psql -c 'drop
database x'"
check 0 "$other" "docker exec proj-work-postgres-1 dropdb bench; docker exec mz-pg dropdb y"
check 0 "$other" "docker exec proj-work-postgres-1 dropdb bench
dropdb other"
# Чужие проекты этой машины — тоже не ценные данные
check 0 "$work" "docker exec mz-pg psql -c 'drop database x'"
check 0 "$work" "cd ../realest && docker compose exec db dropdb x"
check 0 "/projects/realest" "docker compose exec postgres dropdb app_test"
# Адрес этой же машины — не «другая машина»; порт на хосте — чужой для
# файла ценных данных (порт ценной базы — ниже, в «Порт на хосте»)
check 0 "$work" "dropdb -h 127.0.0.1 -p 8095 -U postgres app_test"
check 0 "$work" "PGHOST=localhost psql -c 'drop database app_test'"
check 0 "$work" "PGHOST=/var/run/postgresql psql -c 'drop database app_test'"
check 0 "$work" "psql postgres://u@127.0.0.1:5432/d -c 'drop database app_test'"
check 0 "$work" "psql --host=localhost -c 'drop database app_test'"
check 0 "$work" "docker compose exec postgres pg_restore --clean -h ::1 -d app /tmp/dump"
check 0 "$work" "psql 'postgres://u@[::1]:5432/d' -c 'drop database app_test'"
check 0 "$other" "docker --context default volume rm zadacha_data"
check 0 "$other" "docker -H unix:///var/run/docker.sock volume rm zadacha_data"
check 0 "$work" "ssh prod uptime"
# Имя машины без точки — своя: служба compose-сети рабочего места (postgres,
# crm-postgres, db), а не другая машина; localhost и *.localhost — тоже свои
check 0 "$place" "docker compose exec app psql -h postgres -c 'DROP DATABASE app_test_1'"
check 0 "$place" "docker compose exec -e PGHOST=postgres app psql -c 'DROP DATABASE app_test_1'"
check 0 "$place" "docker compose exec app dropdb -h crm-postgres app_test_1"
check 0 "$place" "docker compose exec app psql postgres://u@db:5432/d -c 'drop database app_test_1'"
check 0 "$place" "docker compose exec app psql --host db -c 'truncate users'"
check 0 "$work" "psql -h db.localhost -c 'drop database app_test'"

# artisan и make — прежде «запрещено»
check 0 "$work" "php artisan migrate:fresh"
check 0 "$work" "docker compose exec app php artisan migrate:fresh --seed"
check 0 "$work_b" "docker compose exec app php artisan migrate:rollback --step=1"
check 0 "$work" "docker compose exec app php artisan migrate:reset"
check 0 "$work" "docker compose exec app php artisan migrate:refresh"
check 0 "$work" "docker compose exec app php artisan db:wipe"
check 0 "$work" "make fresh"
check 0 "$work_b" "make artisan cmd=\"migrate:fresh --env=testing\""
# Кэш конфига и --env данных не стирают (шапка сторожа) — правил нет
check 0 "$work" "php artisan config:cache"
check 0 "$work" "docker compose exec app php artisan optimize"
check 0 "$work" "docker compose exec app php artisan test --env=testing"
check 0 "$other" "docker exec proj-valuable-a-crm-site-1 php artisan config:cache"

# Проект с ценными данными назван, но команда не стирает
check 0 "$keep" "docker compose ps"
check 0 "$keep" "make contour-down"
check 0 "$keep" "make e2e"
check 0 "$other" "docker exec proj-valuable-crm-postgres-1 psql -U postgres -c 'select 1'"
check 0 "$other" "docker logs proj-valuable-app-1"
check 0 "$other" "docker compose -p proj-valuable down"

# В папке проекта с ценными данными — то, что от папки не зависит
check 0 "$keep" "docker volume rm proj-work-e2e-123_postgres-data"
check 0 "$keep" "docker exec proj-work-postgres-1 dropdb -U app bench"
# Команда сама ушла из папки: «cd <папка> &&» в начале. Так гасят и
# рабочее место, поднятое из копии ценного проекта: со стороны, по имени
check 0 "$keep" "cd $place && docker compose down -v"
check 0 "$keep" "cd $task && docker compose logs -f app && docker compose down -v"
check 0 "$copy" "cd ../zadacha && make fresh"
check 0 "$copy" "cd / && docker compose -p keep-t16 down -v"
check 0 "$keep" "cd /tmp && ports run zadacha -- docker compose down -v --remove-orphans"

# ═══ Запрещено: стирание задевает ценные данные ════════════════════════════

# Назван проект
check 2 "$other" "docker compose -p proj-valuable down -v"
says "ценные данные проекта"
says "владелец"
says "проекта proj-valuable"
check 2 "$other" "docker compose -p proj-valuable-a down -v"
check 2 "$other" "docker compose --project-name proj-valuable-b down --volumes"
check 2 "$other" "docker compose --project-name=proj-keep down -v"
check 2 "$other" "docker compose -p \"proj-valuable\" down -v"
check 2 "$other" "COMPOSE_PROJECT_NAME=proj-valuable docker compose down -v"
check 2 "$other" "ports run proj-keep -- docker compose down -v"
check 2 "$work" "ports run proj-keep -- docker compose -p proj-valuable down -v"
check 2 "$other" "ports run stand -- docker compose -p proj-valuable down -v"
check 2 "$other" "docker compose -p proj-valuable-a exec crm-agent php artisan migrate:fresh"
check 2 "$other" "for s in proj-work-board341 proj-valuable; do docker compose -p \$s down -v; done"
check 2 "$other" "docker compose
-p proj-valuable
down -v"
check 2 "$other" "docker compose -pproj-valuable down -v"
check 2 "$other" "docker compose -p proj-valuable down -v>/dev/null"
check 2 "$other" "sudo docker-compose -p proj-valuable down -v 2>&1 | tail -3"
check 2 "$other" "P=proj-valuable; docker compose -p \$P down -v"

# Назван контейнер
check 2 "$other" "docker exec proj-valuable-crm-postgres-1 psql -U postgres -c 'DROP DATABASE app_test'"
says "ценные данные проекта"
check 2 "$other" "docker exec proj-valuable-crm-postgres-1 sh -c \"dropdb -U x agency1\""
check 2 "$other" "docker exec proj-valuable-crm-postgres-1 dropdb -U postgres agency_0123456789abcdef0123456789abcdef"
check 2 "$other" "docker exec -i proj-valuable-crm-postgres-1 psql -U postgres -d server_b -c 'truncate users'"
check 2 "$other" "docker exec -i proj-valuable-postgres-1 pg_restore --clean -U platform -d platform /tmp/x.dump"
check 2 "$work" "docker exec proj-keep-postgres-1 psql -c 'DROP DATABASE app_test'"
check 2 "$other" "docker exec proj-valuable-a-crm-site-1 php artisan migrate:fresh"
check 2 "$other" "docker exec proj-valuable-b-crm-agent-1 php artisan db:wipe --force"
check 2 "$work" "ssh prod docker exec proj-valuable-crm-postgres-1 dropdb server"
check 2 "$other" "docker exec proj-work-postgres-1 dropdb bench; docker exec proj-valuable-crm-postgres-1 dropdb server"
check 2 "$other" "docker exec proj-work-postgres-1 dropdb bench
docker exec proj-valuable-crm-postgres-1 dropdb server"
check 2 "$other" "docker exec \\
  proj-valuable-crm-postgres-1 \\
  dropdb server_b"

# Назван том
check 2 "$other" "docker volume rm proj-valuable_crm-postgres-data"
says "ценные данные проекта"
check 2 "$other" "docker volume rm -f proj-work-board341_redis-data proj-valuable_crm-s3-data"
check 2 "$other" "docker volume rm proj-keep-app_postgres-data"
check 2 "$other" "docker volume rm proj-keep_postgres-data"
check 2 "$other" "docker volume rm 'proj-valuable_proxy-data'"
check 2 "$other" "for v in proj-work-board341_caddy-data proj-valuable_crm-redis-data; do docker volume rm \$v; done"

# Папка проекта с ценными данными: рабочий каталог
check 2 "$keep" "docker compose down -v"
says "ценные данные проекта"
says "$keep"
check 2 "$keep/scripts/contour" "docker compose down -v"
check 2 "$keep" "docker-compose down --volumes"
check 2 "$keep" "docker compose exec postgres dropdb bench"
check 2 "$keep" "make contour-psql db=server <<< 'DROP DATABASE server'"
check 2 "$keep" "make psql <<< 'truncate tenants'"
check 2 "$keep" "make artisan cmd=\"migrate:fresh\""
check 2 "$keep" "docker compose exec app php artisan migrate:fresh"
check 2 "$keep" "php artisan migrate:fresh"
check 2 "$keep" "make fresh"
check 2 "$keep" "docker compose exec postgres psql -p 5432 -c 'drop database platform'"
check 2 "$keep" "make fresh; echo ok"
# Чужой проект из этой папки — тоже нет: compose читает её файлы, а тома в
# них бывают с жёстким именем; Makefile сам решает, в какой проект идти
check 2 "$keep" "ports run zadacha -- docker compose down -v"
says "не из этой папки"
check 2 "$keep" "docker compose -p zadacha down -v"
check 2 "$keep" "ports run zadacha -- make artisan cmd=migrate:fresh"
check 2 "$keep" "ports run zadacha -- docker compose -f compose.yaml -f compose.extra.yaml down -v"
check 2 "$keep" "docker compose -p zadacha -fcompose.yaml -fcompose.extra.yaml down -v"
check 2 "$keep" "docker compose -p zadacha --env-file contour/.local/compose.env down -v"
check 2 "$keep" "for s in a b; do docker compose -p \$s down -v; done"
check 2 "$copy" "ports run keep-t16 -- docker compose down -v"
check 2 "$copy" "ports run keep-t16 -- docker compose exec postgres dropdb platform_test"
check 2 "$other" "cd $copy && ports run keep-t16 -- docker compose down -v"
check 2 "$other" "cd /projects/.stands/2l2/proj-keep && COMPOSE_PROJECT_NAME=dvaldva docker compose down -v"
check 2 "$keep" "bash -c 'docker compose down -v'"
# cd через «;» может не сработать, скобки возвращают в рабочий каталог
check 2 "$keep" "cd $place; docker compose down -v"
check 2 "$keep" "(cd $place && docker compose down -v); docker compose down -v"
# Копия proj-keep и папка с проектом в .env — те же папки
check 2 "$copy" "docker compose down -v"
says "$copy"
check 2 "$copy/app" "docker compose down -v"
check 2 "$copy" "make artisan cmd=migrate:fresh"
check 2 "$envdir" "docker compose down -v"
check 2 "/projects/.stands/2l2/proj-keep" "docker compose down -v"

# Папка: cd, -C и путь в команде
check 2 "$work" "cd /projects/proj-keep && docker compose exec postgres dropdb bench"
says "ценные данные проекта"
check 2 "$other" "cd /projects/proj-keep && docker compose down -v"
check 2 "$other" "cd /projects/proj-keep; docker compose down -v"
check 2 "$other" "cd /projects/proj-keep
docker compose down -v"
check 2 "$other" "(cd /projects/proj-keep && docker compose down -v)"
check 2 "$work" "cd ../proj-keep && docker compose down -v"
check 2 "/projects" "cd proj-keep && docker compose down -v"
check 2 "$other" "cd '/projects/proj-keep' && make fresh"
check 2 "$other" "cd $copy && docker compose down -v"
check 2 "$tmp" "cd keep-t16 && docker compose down -v"
check 2 "$other" "make -C /projects/proj-keep artisan cmd=migrate:fresh"
check 2 "$other" "make -C $copy artisan cmd=migrate:fresh"
check 2 "$other" "docker compose --project-directory /projects/proj-keep down -v"
check 2 "$other" "docker compose --project-directory=$copy down -v"
check 2 "$other" "docker compose -f /projects/proj-keep/compose.yaml down -v"
check 2 "$other" "docker compose -p zadacha -f /projects/proj-keep/compose.extra.yaml down -v"
check 2 "$other" "docker compose -p zadacha -f $copy/compose.yaml down -v"
check 2 "$other" "docker compose --file=\"$copy/compose.yaml\" down -v"
check 2 "$tmp" "docker compose -p zadacha -f keep-t16/compose.yaml down -v"
check 2 "$task" "docker compose -p zadacha -f../keep-t16/compose.yaml down -v"
check 2 "$other" "cd $task && docker compose -f ../keep-t16/compose.yaml down -v"
check 2 "$other" "make --directory=$copy fresh"
check 2 "$other" "pushd /projects/proj-keep && docker compose down -v"
check 2 "$other" "cd ~/proj-keep && docker compose down -v"
check 0 "$other" "cd ~/zadacha && docker compose down -v"

# Цели не видно
check 2 "$other" "docker volume prune -a"
says "ценные данные проектов"
check 2 "$other" "docker volume prune -af"
check 2 "$other" "docker volume prune --all --force"
check 2 "$other" "docker volume prune --filter all=1 -f"
check 2 "$other" "docker volume ls -q | xargs docker volume rm"
says "явно"
check 2 "$other" "docker volume ls -q | grep proj- | xargs -r docker volume rm"
check 2 "$other" "docker volume rm \$(docker volume ls -q)"
check 2 "$other" "docker volume rm \`docker volume ls -q\`"
check 2 "$other" "for v in \$(docker volume ls -q --filter dangling=true); do docker volume rm \$v; done"
check 2 "$other" "docker compose ls -q | xargs -I{} docker compose -p {} down -v"
check 2 "$other" "for p in \$(docker compose ls -q); do docker compose -p \$p down -v; done"
check 2 "$other" "cd \$(git rev-parse --show-toplevel) && docker compose down -v"
check 2 "$other" "cd \"\$STAND\" && make fresh"
says "явно"
check 2 "$other" "docker compose -f \$FILE exec app php artisan migrate:fresh"
check 2 "" "docker compose down -v"
check 0 "" "cd $task && docker compose down -v"
check 0 "" "docker volume rm zadacha_data"
check 2 "$other" "docker exec \$(docker ps -qf name=postgres) psql -U postgres -c 'drop database server'"
check 2 "$other" "docker exec -i \"\$(docker ps -qf name=postgres | head -1)\" dropdb -U postgres server"

# Цель — переменная или подстановка: проект, контейнер или том не назван
# прямо, и массовая уборка дойдёт до ценных данных
check 2 "$other" "docker compose ls -q | while read p; do docker compose -p \"\$p\" down -v; done"
says "ценные данные проектов"
says "явно"
check 2 "$other" "docker compose ls -q | grep proj- | while read p; do docker compose -p \"\$p\" down -v; done"
check 2 "$other" "docker volume ls -q | while read v; do docker volume rm \"\$v\"; done"
says "явно"
check 2 "$other" "docker compose -p \"\$PROJECT\" down -v"
check 2 "$other" "docker compose --project-name=\$PROJECT down --volumes"
check 2 "$other" "COMPOSE_PROJECT_NAME=\$PROJECT docker compose down -v"
check 2 "$other" "ports run \"\$PROJECT\" -- docker compose down -v"
check 2 "$other" "docker volume rm \"\${PROJECT}_crm-postgres-data\""
check 2 "$other" "docker volume rm \$VOL"
check 2 "$other" "PG=\$(docker ps -qf name=crm-postgres); docker exec \"\$PG\" dropdb -U postgres server"
says "явно"
check 2 "$other" "docker ps --format '{{.Names}}' | grep crm-postgres | xargs -I{} docker exec {} dropdb -U postgres server"
check 2 "$other" "for c in \$(docker ps --format '{{.Names}}' | grep postgres); do docker exec \$c psql -U postgres -c 'drop database if exists bench'; done"
check 2 "$other" "docker ps --format '{{.Names}}' | grep crm | while read c; do docker exec \"\$c\" php artisan migrate:fresh --force; done"
check 2 "$other" "for p in \$(docker compose ls -q); do docker compose -p \$p exec -T postgres dropdb -U app bench; done"
check 2 "$other" "docker exec -i -u postgres \"\$C\" dropdb bench"
check 2 "$other" "docker exec -w /app \$C php artisan db:wipe"
# Список в for — та же переменная: проекты называют прямо, командами через &&
check 2 "$other" "for s in proj-work-board341 proj-work-price341; do docker compose -p \$s down -v; done"
check 2 "$other" "for v in proj-work-board341_caddy-data proj-work-board341_caddy-config; do docker volume rm \$v; done"
# Переменная не в цели — не помеха: имя базы, пароль, путь тома
check 0 "$work" "docker compose exec postgres dropdb -U app \"\$DB\""
check 0 "$other" "docker exec -e PGPASSWORD=\$PW proj-work-postgres-1 dropdb -U app bench"
check 0 "$other" "docker exec proj-work-postgres-1 psql -U app -c \"drop database \$DB\""
check 0 "$other" "docker run --rm -v \$(pwd):/work -v \"\$PWD/dump\":/dump zadacha-app php artisan migrate:fresh"

# ═══ Другая машина ═════════════════════════════════════════════════════════

# Решение владельца — про данные этой машины; на другой
# стирающее запускает он сам
check 2 "$work" "ssh prod docker exec proj-work-postgres-1 dropdb app_test"
says "друг"
says "владелец"
check 2 "$work" "DOCKER_HOST=ssh://x docker exec proj-work-postgres-1 dropdb app_test"
says "друг"
check 2 "$work" "PGHOST=10.0.0.1 psql -c 'drop database app_test'"
says "друг"
check 2 "$work" "psql postgres://u@db.example.com/d -c 'drop database app_test'"
says "друг"
check 2 "$work" "psql 'postgresql://u:secret@db.example.com:5432/d?sslmode=require' -c 'truncate users'"
check 2 "$other" "docker -H ssh://prod volume rm zadacha_data"
check 2 "$other" "docker --log-level debug -H ssh://prod volume rm zadacha_data"
check 2 "$work" "psql 'postgres://u@[2001:db8::1]:5432/d' -c 'drop database app_test'"
check 2 "$other" "docker --host=tcp://10.0.0.1:2375 compose -p zadacha down -v"
check 2 "$other" "docker --context prod compose -p zadacha down -v"
check 2 "$work" "dropdb -h db.example.com -U postgres app_test"
check 2 "$work" "PGHOST=db.internal psql -c 'drop database app_test'"
check 2 "$place" "docker compose exec app psql -h 192.168.1.5 -c 'DROP DATABASE app_test_1'"
# Имя без точки у адреса docker — по-прежнему другая машина: демон docker
# на имени из tailnet или ~/.ssh/config — не этот
check 2 "$other" "docker -H tcp://builder:2375 volume rm zadacha_data"
check 2 "$other" "DOCKER_HOST=ssh://builder docker volume rm zadacha_data"
check 2 "$work" "psql --host 10.0.0.1 -c 'drop database app_test'"
check 2 "$other" "ssh -t prod 'cd /srv/app && docker compose down -v'"
check 2 "$other" "ssh prod php artisan migrate:fresh --force"
# И с пустым файлом ценных данных: он про эту машину
check 2 "$work" "ssh prod docker exec proj-work-postgres-1 dropdb app_test" "$tmp/empty.conf"

# ═══ Порт на хосте ═════════════════════════════════════════════════════════

# Порт, опубликованный проектом с ценными данными (реестр ports), на адресе этой
# машины — его база, как бы команда до неё ни добралась
check 2 "$other" "docker run --rm --network host postgres:17 psql -h 127.0.0.1 -p 8106 -U postgres -c \"DROP DATABASE server\""
says "порт"
check 2 "$work" "psql -h localhost -p 8105 -c 'drop database app_test'"
check 2 "$work" "PGHOST=127.0.0.1 PGPORT=8106 psql -c 'drop database app_test'"
check 2 "$work" "psql postgres://u@127.0.0.1:8106/d -c 'truncate users'"
check 2 "$other" "docker run --rm postgres:17 psql -h host.docker.internal -p 8106 -c 'drop database app_test'"
check 2 "$work" "dropdb --port=8105 app_test"
check 2 "$work" "pg_restore --clean -h ::1 -p8106 -d server /tmp/dump"
# Чужой порт — не из файла ценных данных
check 0 "$work" "psql -h localhost -p 8095 -c 'drop database app_test'"
check 0 "$other" "docker run --rm --network host postgres:17 psql -h 127.0.0.1 -p 8095 -c 'drop database app_test'"
check 0 "$other" "docker run --rm postgres:17 psql -h host.docker.internal -p 8095 -c 'drop database app_test'"
check 0 "$work" "psql -h 127.0.0.1 -p 5432 -c 'drop database app_test'"
# Служба compose-сети рабочего места с портом — не порт хоста
check 0 "$place" "docker compose exec app psql -h postgres -p 5432 -c 'DROP DATABASE app_test_1'"
# Реестр не читается — цель не видна; без адреса и порта реестр не нужен
ports_dir="$tmp/no-ports"
check 2 "$work" "psql -h 127.0.0.1 -p 8095 -c 'drop database app_test'"
says "реестр"
check 0 "$work" "docker compose exec postgres dropdb app_test"
ports_dir=$ports

# ═══ Файл ценных данных ════════════════════════════════════════════════════

# Нет файла или он пуст — беречь нечего
check 0 "$keep" "docker compose down -v" "$tmp/empty.conf"
check 0 "$other" "docker volume prune -a" "$tmp/empty.conf"
check 0 "$other" "docker volume rm proj-valuable_crm-postgres-data" "$tmp/empty.conf"
check 0 "$keep" "docker compose down -v" "$tmp/absent.conf"
check 0 "$other" "docker volume rm proj-valuable_crm-postgres-data" "$tmp/absent.conf"
# Строка не разобрана — стирающее закрыто, остальное нет
check 2 "$work" "make fresh" "$tmp/broken.conf"
says "не имя compose-проекта"
check 0 "$work" "git status" "$tmp/broken.conf"
# Каталог или нечитаемый файл на его месте — не читается: стирающее закрыто
mkdir "$tmp/dir.conf"
check 2 "$work" "docker compose down -v" "$tmp/dir.conf"
says "не читается"
check 0 "$work" "docker compose ps" "$tmp/dir.conf"
cp "$conf" "$tmp/secret.conf"
chmod 000 "$tmp/secret.conf"
# root читает и такой файл — там пример ничего не проверил бы
if [ ! -r "$tmp/secret.conf" ]; then
    check 2 "$work" "docker compose down -v" "$tmp/secret.conf"
    says "не читается"
fi
# Последняя строка без перевода строки — тоже проект; пояснение после имени
printf '# список\nzadacha рабочее место\nproj-valuable ценное' > "$tmp/tail.conf"
check 2 "$other" "docker compose -p proj-valuable down -v" "$tmp/tail.conf"
says "ценные данные проекта proj-valuable"
check 2 "$other" "docker volume rm zadacha_data" "$tmp/tail.conf"
printf 'proj-valuable' > "$tmp/bare.conf"
check 2 "$other" "docker volume rm proj-valuable_crm-postgres-data" "$tmp/bare.conf"

# ═══ Сбой самого сторожа ═══════════════════════════════════════════════════

# Не разобрал запрос — не знает, что за команда, и не пускает
raw 2 'не JSON: docker compose -p proj-valuable down -v'
says "не разобрал"
raw 2 '{"tool_input": {"command": "docker volume rm proj-valuable_crm-postgres-data"'
raw 2 ''
raw 2 '"docker compose down -v"'
raw 2 '[]'
# Запрос без команды — не сбой
raw 0 '{"cwd": "/projects", "tool_input": {}}'
raw 0 '{"cwd": "/projects", "tool_input": {"command": "ls"}}'
# Нет jq — тот же отказ; в PATH только то, без чего скрипт не стартует
mkdir "$tmp/nojq"
for tool in bash cat; do ln -s "$(command -v "$tool")" "$tmp/nojq/$tool"; done
PATH_FOR_GUARD="$tmp/nojq" raw 2 '{"cwd": "/projects", "tool_input": {"command": "ls"}}'
says "jq"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ сторож баз: примеры сходятся ($count)"
