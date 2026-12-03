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

bad=0
count=0

# check <код> <папка> <команда> [список стендов]
check() {
    local want=$1 cwd=$2 cmd=$3 list=${4:-$conf} got=0 out
    count=$((count + 1))
    out=$(jq -n --arg cwd "$cwd" --arg cmd "$cmd" '{cwd: $cwd, tool_input: {command: $cmd}}' \
        | GUARD_DESTRUCTIVE_DB_CONF="$list" "$guard" 2>&1 >/dev/null) || got=$?
    if [ "$got" != "$want" ]; then
        echo "  ✖ ждали $want, вышло $got: ($cwd) $cmd"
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
check 0 "$other" "for s in listate-board341 listate-price341; do docker compose -p \$s down -v; done"
check 0 "$other" "for v in listate-board341_caddy-data listate-board341_caddy-config; do docker volume rm \$v; done"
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
# Чужие проекты и другие машины — тоже не защищённые стенды
check 0 "$crm" "docker exec mz-pg psql -c 'drop database x'"
check 0 "$crm" "cd ../realest && docker compose exec db dropdb x"
check 0 "/projects/realest" "docker compose exec postgres dropdb listate_test"
check 0 "$crm" "ssh prod docker exec listate-postgres-1 dropdb listate_test"
check 0 "$crm" "DOCKER_HOST=ssh://x docker exec listate-postgres-1 dropdb listate_test"
check 0 "$crm" "PGHOST=10.0.0.1 psql -c 'drop database listate_test'"
check 0 "$crm" "psql postgres://u@h/d -c 'drop database listate_test'"
# Порт базы на хосте сторож не разбирает (см. шапку сторожа)
check 0 "$crm" "dropdb -h 127.0.0.1 -p 8106 -U postgres listate_test"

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

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ сторож баз: примеры сходятся ($count)"
