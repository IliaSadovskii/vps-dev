#!/usr/bin/env bash
# Примеры решений уборки Docker (vps-dev-docker-gc): чьи тома она не сносит.
# Список берётся из файла ценных данных машины (план paseo-process, Р6) —
# здесь свой, временный: настоящий /etc/vps-dev/valuable-data.conf не
# читается, Docker не вызывается — проверяется только решение protected().
set -euo pipefail

gc="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/dockergc/files/vps-dev-docker-gc"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

printf '# ценные данные\nproj-valuable   общая база\n\nproj-keep' > "$tmp/valuable.conf"
: > "$tmp/empty.conf"
mkdir "$tmp/dir.conf"

bad=0
count=0

# check <да|нет> <файл> <проект> [том]: protected(проект, том)
check() {
    local want=$1 file=$2 project=$3 volume=${4:-} got
    count=$((count + 1))
    got=$(VPS_DEV_VALUABLE_DATA="$file" python3 -I -c '
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("gc", sys.argv[1])
spec = importlib.util.spec_from_loader("gc", loader)
gc = importlib.util.module_from_spec(spec)
loader.exec_module(gc)
print("да" if gc.protected(sys.argv[2], sys.argv[3]) else "нет")
' "$gc" "$project" "$volume" 2>&1) || got="сбой: $got"
    if [ "$got" != "$want" ]; then
        echo "  ✖ ждали $want, вышло $got: файл $file, проект «$project», том «$volume»"
        bad=1
    fi
}

# Проект из файла — по метке compose или по началу имени тома
check да "$tmp/valuable.conf" proj-valuable
check да "$tmp/valuable.conf" proj-keep
check да "$tmp/valuable.conf" "" proj-valuable_postgres-data
check нет "$tmp/valuable.conf" proj-work
check нет "$tmp/valuable.conf" proj-valuable-t16
check нет "$tmp/valuable.conf" "" proj-work_postgres-data
# Пояснение после имени — не проект
check нет "$tmp/valuable.conf" общая
# Нет файла или он пуст — беречь нечего
check нет "$tmp/absent.conf" proj-valuable
check нет "$tmp/empty.conf" proj-valuable "proj-valuable_data"
# Не читается — не знаем, что беречь: бережём всё
check да "$tmp/dir.conf" proj-work
check да "$tmp/dir.conf" "" anything_data

if [ "$bad" -ne 0 ]; then
    exit 1
fi
echo "  ✔ уборка Docker: примеры сходятся ($count)"
