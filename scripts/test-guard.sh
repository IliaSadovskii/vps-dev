#!/usr/bin/env bash
# Примеры решений сторожа guard-destructive-db: код выхода, папка, команда.
# Сторож держится на регулярных выражениях, и правка легко откроет лишнее.
# Список защищённых стендов и папки-образцы с compose-файлом — свои,
# временные: настоящий /etc/vps-dev/guard-destructive-db.conf не читается.
# Папок /projects/… из примеров может не быть вовсе (CI) — решение по ним
# даёт имя папки, от содержимого оно не зависит.
set -euo pipefail

guard="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/guard-destructive-db"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Как на машине разработки: контур CRM, его полосы a и b, платформа.
conf="$tmp/stands.conf"
cat > "$conf" <<'EOF'
# проект, пробел, название стенда
listate-contour стенды A и B (контур CRM и платформа)
listate-contour-a стенды A и B (контур CRM и платформа)
listate-contour-b стенды A и B (контур CRM и платформа)
listate-platform стенды A и B (контур CRM и платформа)
EOF
: > "$tmp/empty.conf"
echo 'listate.contour стенд' > "$tmp/broken.conf"

crm=/projects/listate-crm              # основная папка CRM: проект listate, окружение тестов
lane=/projects/.stands/listate-crm-b   # копия полосы b: проект listate-b, окружение тестов
stand=/projects/.stands/listate-crm-board-speed-341
platform=/projects/listate-platform    # папка контура и платформы
other=/projects/vps-dev
# Копия платформы под другим именем: проект выдаёт name: её compose-файла.
copy="$tmp/platforma-t16"
mkdir -p "$copy/app"
printf 'name: listate-platform\nservices: {}\n' > "$copy/compose.yaml"
# Папка, где проект контура назван в .env.
envdir="$tmp/kontur"
mkdir -p "$envdir"
printf 'APP_ENV=local\nCOMPOSE_PROJECT_NAME=listate-contour\n' > "$envdir/.env"
# Обычный стенд задачи со своим compose-файлом.
task="$tmp/zadacha"
mkdir -p "$task"
printf 'name: zadacha\nservices: {}\n' > "$task/compose.yaml"

# Реестр портов (как /var/lib/vps-dev/ports): блок платформы с портами
# базы контура и платформы, блок CRM — чужой для списка стендов.
ports="$tmp/ports"
mkdir -p "$ports"
cat > "$ports/listate-platform.env" <<'EOF'
BASE_PORT=8100
APP_PORT=8100   # Платформа: консоль
FORWARD_DB_PORT=8105
CONTOUR_DB_PORT=8106   # Контур: база CRM (DbGate)
EOF
cat > "$ports/listate-crm.env" <<'EOF'
BASE_PORT=8090
FORWARD_DB_PORT=8095     # PostgreSQL
EOF
ports_dir=$ports

bad=0
count=0

# check <код> <папка> <команда> [список стендов]
check() {
    local want=$1 cwd=$2 cmd=$3 list=${4:-$conf} got=0 out
    count=$((count + 1))
    out=$(jq -n --arg cwd "$cwd" --arg cmd "$cmd" '{cwd: $cwd, tool_input: {command: $cmd}}' \
        | GUARD_DESTRUCTIVE_DB_CONF="$list" GUARD_DESTRUCTIVE_DB_PORTS="$ports_dir" "$guard" 2>&1 >/dev/null) || got=$?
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
        | PATH="${PATH_FOR_GUARD:-$PATH}" GUARD_DESTRUCTIVE_DB_CONF="$conf" GUARD_DESTRUCTIVE_DB_PORTS="$ports_dir" "$guard" 2>&1 >/dev/null) || got=$?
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

# ═══ Разрешено: всё, что не задевает защищённый стенд ══════════════════════

check 0 "$other" "ls"
check 0 "$crm" "make clean-test"

# Тома и стенды задач — прежде «запрещено»
check 0 "$crm" "docker compose down -v"
check 0 "$lane" "docker compose down --volumes --remove-orphans"
check 0 "$stand" "docker compose down -v"
check 0 "$other" "docker compose -p listate-board341 down -v"
check 0 "$other" "docker compose --project-name=listate-crm-dictionary-341 down -v"
check 0 "$other" "ports run stand -- docker compose down -v"
check 0 "$other" "cd $stand && docker compose down -v --remove-orphans"
check 0 "$task" "docker compose down -v"
check 0 "$crm" "docker volume rm x"
check 0 "$other" "docker volume rm listate-board341_postgres-data listate-board341_redis-data listate-price341_garage-data"
check 0 "$other" "docker compose -p listate-board341 down -v && docker compose -p listate-price341 down -v"
# Стенд задачи платформы — не платформа: имя проекта сверяется точно
check 0 "$other" "ports run listate-platform-t16 -- docker compose down -v"
check 0 "$other" "docker compose -p listate-contour-probe down -v"
# Уборка без именованных томов
check 0 "$other" "docker volume prune -f"
check 0 "$other" "docker system prune -f"
check 0 "$other" "docker system prune -af --volumes"

# Базы — прежде «запрещено» всё, кроме узкого списка тестовых баз CRM
check 0 "$other" "docker exec listate-postgres-1 psql -U listate -d listate_owner -c 'DROP DATABASE bench'"
check 0 "$other" "docker exec listate-b-postgres-1 psql -U listate -c 'drop database if exists \"listate_test_x\" with (force);'"
check 0 "$other" "docker exec -i listate-b-postgres-1 dropdb -U listate --if-exists listate_volume"
check 0 "$crm" "docker compose exec -T postgres dropdb -U listate listate_test_server_test_1_agency_ab12"
check 0 "$lane" "docker compose exec postgres psql -U listate -c \"drop database agency_0123456789abcdef0123456789abcdef\""
check 0 "$crm" "docker compose exec postgres psql -U listate -c 'DROP DATABASE listate_owner'"
check 0 "$crm" "docker compose exec postgres psql -U listate -c \"DROP DATABASE \\\"listate\\\"\""
check 0 "$crm" "docker compose exec postgres dropdb listate"
check 0 "$other" "docker exec listate-postgres-1 dropdb -U listate listate_owner"
check 0 "$crm" "D=listate; docker compose exec postgres psql -c \"drop database \$D\""
check 0 "$other" "docker exec listate-postgres-1 psql -U listate -d listate_owner -c 'TRUNCATE users'"
check 0 "$crm" "docker compose exec postgres psql -d listate -c 'DROP OWNED BY listate'"
check 0 "$crm" "docker compose exec -T postgres pg_restore --clean -d listate /tmp/dump"
check 0 "$crm" "psql -c 'drop
database x'"
check 0 "$other" "docker exec listate-postgres-1 dropdb bench; docker exec mz-pg dropdb y"
check 0 "$other" "docker exec listate-postgres-1 dropdb bench
dropdb other"
# Чужие проекты этой машины — тоже не защищённые стенды
check 0 "$crm" "docker exec mz-pg psql -c 'drop database x'"
check 0 "$crm" "cd ../realest && docker compose exec db dropdb x"
check 0 "/projects/realest" "docker compose exec postgres dropdb listate_test"
# Адрес этой же машины — не «другая машина»; порт на хосте — чужой для
# списка стендов (порт защищённого стенда — ниже, в «Порт стенда на хосте»)
check 0 "$crm" "dropdb -h 127.0.0.1 -p 8095 -U postgres listate_test"
check 0 "$crm" "PGHOST=localhost psql -c 'drop database listate_test'"
check 0 "$crm" "PGHOST=/var/run/postgresql psql -c 'drop database listate_test'"
check 0 "$crm" "psql postgres://u@127.0.0.1:5432/d -c 'drop database listate_test'"
check 0 "$crm" "psql --host=localhost -c 'drop database listate_test'"
check 0 "$crm" "docker compose exec postgres pg_restore --clean -h ::1 -d listate /tmp/dump"
check 0 "$crm" "psql 'postgres://u@[::1]:5432/d' -c 'drop database listate_test'"
check 0 "$other" "docker --context default volume rm zadacha_data"
check 0 "$other" "docker -H unix:///var/run/docker.sock volume rm zadacha_data"
check 0 "$crm" "ssh prod uptime"
# Имя машины без точки — своя: служба compose-сети стенда (postgres,
# crm-postgres, db), а не другая машина; localhost и *.localhost — тоже свои
check 0 "$stand" "docker compose exec app psql -h postgres -c 'DROP DATABASE listate_test_1'"
check 0 "$stand" "docker compose exec -e PGHOST=postgres app psql -c 'DROP DATABASE listate_test_1'"
check 0 "$stand" "docker compose exec app dropdb -h crm-postgres listate_test_1"
check 0 "$stand" "docker compose exec app psql postgres://u@db:5432/d -c 'drop database listate_test_1'"
check 0 "$stand" "docker compose exec app psql --host db -c 'truncate users'"
check 0 "$crm" "psql -h db.localhost -c 'drop database listate_test'"

# artisan и make — прежде «запрещено»
check 0 "$crm" "php artisan migrate:fresh"
check 0 "$crm" "docker compose exec app php artisan migrate:fresh --seed"
check 0 "$lane" "docker compose exec app php artisan migrate:rollback --step=1"
check 0 "$crm" "docker compose exec app php artisan migrate:reset"
check 0 "$crm" "docker compose exec app php artisan migrate:refresh"
check 0 "$crm" "docker compose exec app php artisan db:wipe"
check 0 "$crm" "make fresh"
check 0 "$lane" "make artisan cmd=\"migrate:fresh --env=testing\""
# Кэш конфига и --env данных стенда не стирают (шапка сторожа) — правил нет
check 0 "$crm" "php artisan config:cache"
check 0 "$crm" "docker compose exec app php artisan optimize"
check 0 "$crm" "docker compose exec app php artisan test --env=testing"
check 0 "$other" "docker exec listate-contour-a-crm-site-1 php artisan config:cache"

# Защищённый стенд назван, но команда не стирает
check 0 "$platform" "docker compose ps"
check 0 "$platform" "make contour-down"
check 0 "$platform" "make e2e"
check 0 "$other" "docker exec listate-contour-crm-postgres-1 psql -U postgres -c 'select 1'"
check 0 "$other" "docker logs listate-contour-app-1"
check 0 "$other" "docker compose -p listate-contour down"

# В папке защищённого стенда — то, что от папки не зависит
check 0 "$platform" "docker volume rm listate-e2e-123_postgres-data"
check 0 "$platform" "docker exec listate-postgres-1 dropdb -U listate bench"
# Команда сама ушла из папки стенда: «cd <папка> &&» в начале. Так гасят и
# стенд, поднятый из копии защищённого: со стороны, по имени проекта
check 0 "$platform" "cd $stand && docker compose down -v"
check 0 "$platform" "cd $task && docker compose logs -f app && docker compose down -v"
check 0 "$copy" "cd ../zadacha && make fresh"
check 0 "$copy" "cd / && docker compose -p platforma-t16 down -v"
check 0 "$platform" "cd /tmp && ports run zadacha -- docker compose down -v --remove-orphans"

# ═══ Запрещено: стирание задевает защищённый стенд ═════════════════════════

# Назван проект
check 2 "$other" "docker compose -p listate-contour down -v"
says "стенды A и B"
says "владелец"
says "проект listate-contour"
check 2 "$other" "docker compose -p listate-contour-a down -v"
check 2 "$other" "docker compose --project-name listate-contour-b down --volumes"
check 2 "$other" "docker compose --project-name=listate-platform down -v"
check 2 "$other" "docker compose -p \"listate-contour\" down -v"
check 2 "$other" "COMPOSE_PROJECT_NAME=listate-contour docker compose down -v"
check 2 "$other" "ports run listate-platform -- docker compose down -v"
check 2 "$crm" "ports run listate-platform -- docker compose -p listate-contour down -v"
check 2 "$other" "ports run stand -- docker compose -p listate-contour down -v"
check 2 "$other" "docker compose -p listate-contour-a exec crm-agent php artisan migrate:fresh"
check 2 "$other" "for s in listate-board341 listate-contour; do docker compose -p \$s down -v; done"
check 2 "$other" "docker compose
-p listate-contour
down -v"
check 2 "$other" "docker compose -plistate-contour down -v"
check 2 "$other" "docker compose -p listate-contour down -v>/dev/null"
check 2 "$other" "sudo docker-compose -p listate-contour down -v 2>&1 | tail -3"
check 2 "$other" "P=listate-contour; docker compose -p \$P down -v"

# Назван контейнер
check 2 "$other" "docker exec listate-contour-crm-postgres-1 psql -U postgres -c 'DROP DATABASE listate_test'"
says "стенды A и B"
check 2 "$other" "docker exec listate-contour-crm-postgres-1 sh -c \"dropdb -U x agency1\""
check 2 "$other" "docker exec listate-contour-crm-postgres-1 dropdb -U postgres agency_0123456789abcdef0123456789abcdef"
check 2 "$other" "docker exec -i listate-contour-crm-postgres-1 psql -U postgres -d server_b -c 'truncate users'"
check 2 "$other" "docker exec -i listate-contour-postgres-1 pg_restore --clean -U platform -d platform /tmp/x.dump"
check 2 "$crm" "docker exec listate-platform-postgres-1 psql -c 'DROP DATABASE listate_test'"
check 2 "$other" "docker exec listate-contour-a-crm-site-1 php artisan migrate:fresh"
check 2 "$other" "docker exec listate-contour-b-crm-agent-1 php artisan db:wipe --force"
check 2 "$crm" "ssh prod docker exec listate-contour-crm-postgres-1 dropdb server"
check 2 "$other" "docker exec listate-postgres-1 dropdb bench; docker exec listate-contour-crm-postgres-1 dropdb server"
check 2 "$other" "docker exec listate-postgres-1 dropdb bench
docker exec listate-contour-crm-postgres-1 dropdb server"
check 2 "$other" "docker exec \\
  listate-contour-crm-postgres-1 \\
  dropdb server_b"

# Назван том
check 2 "$other" "docker volume rm listate-contour_crm-postgres-data"
says "стенды A и B"
check 2 "$other" "docker volume rm -f listate-board341_redis-data listate-contour_crm-s3-data"
check 2 "$other" "docker volume rm listate-platform-app_postgres-data"
check 2 "$other" "docker volume rm listate-platform_postgres-data"
check 2 "$other" "docker volume rm 'listate-contour_proxy-data'"
check 2 "$other" "for v in listate-board341_caddy-data listate-contour_crm-redis-data; do docker volume rm \$v; done"

# Папка стенда: рабочий каталог
check 2 "$platform" "docker compose down -v"
says "стенды A и B"
says "$platform"
check 2 "$platform/scripts/contour" "docker compose down -v"
check 2 "$platform" "docker-compose down --volumes"
check 2 "$platform" "docker compose exec postgres dropdb bench"
check 2 "$platform" "make contour-psql db=server <<< 'DROP DATABASE server'"
check 2 "$platform" "make psql <<< 'truncate tenants'"
check 2 "$platform" "make artisan cmd=\"migrate:fresh\""
check 2 "$platform" "docker compose exec app php artisan migrate:fresh"
check 2 "$platform" "php artisan migrate:fresh"
check 2 "$platform" "make fresh"
check 2 "$platform" "docker compose exec postgres psql -p 5432 -c 'drop database platform'"
check 2 "$platform" "make fresh; echo ok"
# Чужой проект из папки стенда — тоже нет: compose читает её файлы, а тома в
# них бывают с жёстким именем; Makefile сам решает, в какой проект идти
check 2 "$platform" "ports run zadacha -- docker compose down -v"
says "не из этой папки"
check 2 "$platform" "docker compose -p zadacha down -v"
check 2 "$platform" "ports run zadacha -- make artisan cmd=migrate:fresh"
check 2 "$platform" "ports run zadacha -- docker compose -f compose.yaml -f compose.contour.yaml down -v"
check 2 "$platform" "docker compose -p zadacha -fcompose.yaml -fcompose.contour.yaml down -v"
check 2 "$platform" "docker compose -p zadacha --env-file contour/.local/compose.env down -v"
check 2 "$platform" "for s in a b; do docker compose -p \$s down -v; done"
check 2 "$copy" "ports run platforma-t16 -- docker compose down -v"
check 2 "$copy" "ports run platforma-t16 -- docker compose exec postgres dropdb platform_test"
check 2 "$other" "cd $copy && ports run platforma-t16 -- docker compose down -v"
check 2 "$other" "cd /projects/.stands/2l2/listate-platform && COMPOSE_PROJECT_NAME=dvaldva docker compose down -v"
check 2 "$platform" "bash -c 'docker compose down -v'"
# cd через «;» может не сработать, скобки возвращают в рабочий каталог
check 2 "$platform" "cd $stand; docker compose down -v"
check 2 "$platform" "(cd $stand && docker compose down -v); docker compose down -v"
# Копия платформы и папка с проектом в .env — те же папки стенда
check 2 "$copy" "docker compose down -v"
says "$copy"
check 2 "$copy/app" "docker compose down -v"
check 2 "$copy" "make artisan cmd=migrate:fresh"
check 2 "$envdir" "docker compose down -v"
check 2 "/projects/.stands/2l2/listate-platform" "docker compose down -v"

# Папка стенда: cd, -C и путь в команде
check 2 "$crm" "cd /projects/listate-platform && docker compose exec postgres dropdb bench"
says "стенды A и B"
check 2 "$other" "cd /projects/listate-platform && docker compose down -v"
check 2 "$other" "cd /projects/listate-platform; docker compose down -v"
check 2 "$other" "cd /projects/listate-platform
docker compose down -v"
check 2 "$other" "(cd /projects/listate-platform && docker compose down -v)"
check 2 "$crm" "cd ../listate-platform && docker compose down -v"
check 2 "/projects" "cd listate-platform && docker compose down -v"
check 2 "$other" "cd '/projects/listate-platform' && make fresh"
check 2 "$other" "cd $copy && docker compose down -v"
check 2 "$tmp" "cd platforma-t16 && docker compose down -v"
check 2 "$other" "make -C /projects/listate-platform artisan cmd=migrate:fresh"
check 2 "$other" "make -C $copy artisan cmd=migrate:fresh"
check 2 "$other" "docker compose --project-directory /projects/listate-platform down -v"
check 2 "$other" "docker compose --project-directory=$copy down -v"
check 2 "$other" "docker compose -f /projects/listate-platform/compose.yaml down -v"
check 2 "$other" "docker compose -p zadacha -f /projects/listate-platform/compose.contour.yaml down -v"
check 2 "$other" "docker compose -p zadacha -f $copy/compose.yaml down -v"
check 2 "$other" "docker compose --file=\"$copy/compose.yaml\" down -v"
check 2 "$tmp" "docker compose -p zadacha -f platforma-t16/compose.yaml down -v"
check 2 "$task" "docker compose -p zadacha -f../platforma-t16/compose.yaml down -v"
check 2 "$other" "cd $task && docker compose -f ../platforma-t16/compose.yaml down -v"
check 2 "$other" "make --directory=$copy fresh"
check 2 "$other" "pushd /projects/listate-platform && docker compose down -v"
check 2 "$other" "cd ~/listate-platform && docker compose down -v"
check 0 "$other" "cd ~/zadacha && docker compose down -v"

# Цели не видно
check 2 "$other" "docker volume prune -a"
says "стенды A и B"
check 2 "$other" "docker volume prune -af"
check 2 "$other" "docker volume prune --all --force"
check 2 "$other" "docker volume prune --filter all=1 -f"
check 2 "$other" "docker volume ls -q | xargs docker volume rm"
says "явно"
check 2 "$other" "docker volume ls -q | grep listate | xargs -r docker volume rm"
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
# прямо, и массовая уборка дойдёт до защищённого стенда
check 2 "$other" "docker compose ls -q | while read p; do docker compose -p \"\$p\" down -v; done"
says "стенды A и B"
says "явно"
check 2 "$other" "docker compose ls -q | grep listate | while read p; do docker compose -p \"\$p\" down -v; done"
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
check 2 "$other" "for p in \$(docker compose ls -q); do docker compose -p \$p exec -T postgres dropdb -U listate bench; done"
check 2 "$other" "docker exec -i -u postgres \"\$C\" dropdb bench"
check 2 "$other" "docker exec -w /app \$C php artisan db:wipe"
# Список в for — та же переменная: стенды называют прямо, командами через &&
check 2 "$other" "for s in listate-board341 listate-price341; do docker compose -p \$s down -v; done"
check 2 "$other" "for v in listate-board341_caddy-data listate-board341_caddy-config; do docker volume rm \$v; done"
# Переменная не в цели — не помеха: имя базы, пароль, путь тома
check 0 "$crm" "docker compose exec postgres dropdb -U listate \"\$DB\""
check 0 "$other" "docker exec -e PGPASSWORD=\$PW listate-postgres-1 dropdb -U listate bench"
check 0 "$other" "docker exec listate-postgres-1 psql -U listate -c \"drop database \$DB\""
check 0 "$other" "docker run --rm -v \$(pwd):/work -v \"\$PWD/dump\":/dump zadacha-app php artisan migrate:fresh"

# ═══ Другая машина ═════════════════════════════════════════════════════════

# Решение владельца — про стенды и тестовые базы этой машины; на другой
# стирающее запускает он сам
check 2 "$crm" "ssh prod docker exec listate-postgres-1 dropdb listate_test"
says "друг"
says "владелец"
check 2 "$crm" "DOCKER_HOST=ssh://x docker exec listate-postgres-1 dropdb listate_test"
says "друг"
check 2 "$crm" "PGHOST=10.0.0.1 psql -c 'drop database listate_test'"
says "друг"
check 2 "$crm" "psql postgres://u@db.example.com/d -c 'drop database listate_test'"
says "друг"
check 2 "$crm" "psql 'postgresql://u:secret@db.example.com:5432/d?sslmode=require' -c 'truncate users'"
check 2 "$other" "docker -H ssh://prod volume rm zadacha_data"
check 2 "$other" "docker --log-level debug -H ssh://prod volume rm zadacha_data"
check 2 "$crm" "psql 'postgres://u@[2001:db8::1]:5432/d' -c 'drop database listate_test'"
check 2 "$other" "docker --host=tcp://10.0.0.1:2375 compose -p zadacha down -v"
check 2 "$other" "docker --context prod compose -p zadacha down -v"
check 2 "$crm" "dropdb -h db.example.com -U postgres listate_test"
check 2 "$crm" "PGHOST=db.internal psql -c 'drop database listate_test'"
check 2 "$stand" "docker compose exec app psql -h 192.168.1.5 -c 'DROP DATABASE listate_test_1'"
# Имя без точки у адреса docker — по-прежнему другая машина: демон docker
# на имени из tailnet или ~/.ssh/config — не этот
check 2 "$other" "docker -H tcp://builder:2375 volume rm zadacha_data"
check 2 "$other" "DOCKER_HOST=ssh://builder docker volume rm zadacha_data"
check 2 "$crm" "psql --host 10.0.0.1 -c 'drop database listate_test'"
check 2 "$other" "ssh -t prod 'cd /srv/app && docker compose down -v'"
check 2 "$other" "ssh prod php artisan migrate:fresh --force"
# И с пустым списком стендов: он про эту машину
check 2 "$crm" "ssh prod docker exec listate-postgres-1 dropdb listate_test" "$tmp/empty.conf"

# ═══ Порт стенда на хосте ══════════════════════════════════════════════════

# Порт, опубликованный защищённым стендом (реестр ports), на адресе этой
# машины — его база, как бы команда до неё ни добралась
check 2 "$other" "docker run --rm --network host postgres:17 psql -h 127.0.0.1 -p 8106 -U postgres -c \"DROP DATABASE server\""
says "порт"
check 2 "$crm" "psql -h localhost -p 8105 -c 'drop database listate_test'"
check 2 "$crm" "PGHOST=127.0.0.1 PGPORT=8106 psql -c 'drop database listate_test'"
check 2 "$crm" "psql postgres://u@127.0.0.1:8106/d -c 'truncate users'"
check 2 "$other" "docker run --rm postgres:17 psql -h host.docker.internal -p 8106 -c 'drop database listate_test'"
check 2 "$crm" "dropdb --port=8105 listate_test"
check 2 "$crm" "pg_restore --clean -h ::1 -p8106 -d server /tmp/dump"
# Чужой порт — не стенд из списка
check 0 "$crm" "psql -h localhost -p 8095 -c 'drop database listate_test'"
check 0 "$other" "docker run --rm --network host postgres:17 psql -h 127.0.0.1 -p 8095 -c 'drop database listate_test'"
check 0 "$other" "docker run --rm postgres:17 psql -h host.docker.internal -p 8095 -c 'drop database listate_test'"
check 0 "$crm" "psql -h 127.0.0.1 -p 5432 -c 'drop database listate_test'"
# Служба compose-сети стенда задачи с портом — не порт хоста
check 0 "$stand" "docker compose exec app psql -h postgres -p 5432 -c 'DROP DATABASE listate_test_1'"
# Реестр не читается — цель не видна; без адреса и порта реестр не нужен
ports_dir="$tmp/no-ports"
check 2 "$crm" "psql -h 127.0.0.1 -p 8095 -c 'drop database listate_test'"
says "реестр"
check 0 "$crm" "docker compose exec postgres dropdb listate_test"
ports_dir=$ports

# ═══ Список стендов ════════════════════════════════════════════════════════

# Пустой — беречь нечего
check 0 "$platform" "docker compose down -v" "$tmp/empty.conf"
check 0 "$other" "docker volume prune -a" "$tmp/empty.conf"
check 0 "$other" "docker volume rm listate-contour_crm-postgres-data" "$tmp/empty.conf"
# Нет файла или строка не разобрана — стирающее закрыто, остальное нет
check 2 "$crm" "docker compose down -v" "$tmp/absent.conf"
says "списка защищённых стендов нет"
check 0 "$crm" "docker compose ps" "$tmp/absent.conf"
check 2 "$crm" "make fresh" "$tmp/broken.conf"
says "не имя compose-проекта"
check 0 "$crm" "git status" "$tmp/broken.conf"
# Каталог или нечитаемый файл на месте списка — как «файла нет»
mkdir "$tmp/dir.conf"
check 2 "$crm" "docker compose down -v" "$tmp/dir.conf"
says "списка защищённых стендов нет"
check 0 "$crm" "docker compose ps" "$tmp/dir.conf"
cp "$conf" "$tmp/secret.conf"
chmod 000 "$tmp/secret.conf"
# root читает и такой файл — там пример ничего не проверил бы
if [ ! -r "$tmp/secret.conf" ]; then
    check 2 "$crm" "docker compose down -v" "$tmp/secret.conf"
    says "списка защищённых стендов нет"
fi
# Последняя строка без перевода строки — тоже стенд
printf '# список\nzadacha стенд задачи\nlistate-contour стенды A и B' > "$tmp/tail.conf"
check 2 "$other" "docker compose -p listate-contour down -v" "$tmp/tail.conf"
says "стенды A и B"
check 2 "$other" "docker volume rm zadacha_data" "$tmp/tail.conf"
printf 'listate-contour' > "$tmp/bare.conf"
check 2 "$other" "docker volume rm listate-contour_crm-postgres-data" "$tmp/bare.conf"

# ═══ Сбой самого сторожа ═══════════════════════════════════════════════════

# Не разобрал запрос — не знает, что за команда, и не пускает
raw 2 'не JSON: docker compose -p listate-contour down -v'
says "не разобрал"
raw 2 '{"tool_input": {"command": "docker volume rm listate-contour_crm-postgres-data"'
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
