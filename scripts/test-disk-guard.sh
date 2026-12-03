#!/usr/bin/env bash
# Примеры решений сторожа диска о копиях стендов: какую гасит и сносит,
# какую оставляет. Настоящий Docker не нужен: `docker` и `runuser` подменены,
# копии — клоны git во временном каталоге, а оба каталога обхода
# (DISKGUARD_STANDS_DIRS, DISKGUARD_TMP_DIR) уведены туда же — до настоящих
# /projects/.stands и /tmp сторож из теста не дотягивается.
set -euo pipefail

guard="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/dockergc/files/vps-dev-disk-guard"
work="$(mktemp -d)"
# Случай «каталог не удалился» оставляет каталог без права записи.
trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
bad=0

mkdir "$work/bin"

# Docker из файла: список контейнеров в виде `docker inspect`. `compose -p X
# down` записывает имя проекта в журнал и убирает его контейнеры из списка —
# кроме проектов из FAKE_DOWN_FAIL (down падает) и FAKE_DOWN_STUCK (down
# отвечает нулём, а контейнеры остаются). FAKE_DOCKER_BROKEN — Docker не
# отвечает: ps (`docker ps` падает), inspect (отдаёт не JSON), after-down
# (`docker ps` падает, как только что-нибудь погашено).
cat > "$work/bin/docker" <<'PY'
#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
path = os.environ["FAKE_DOCKER_STATE"]
with open(path, encoding="utf-8") as f:
    state = json.load(f)
project = lambda c: c["Config"]["Labels"].get("com.docker.compose.project")
broken = os.environ.get("FAKE_DOCKER_BROKEN", "")
if broken == "after-down" and os.path.getsize(os.environ["FAKE_DOWN_LOG"]):
    broken = "ps"

if args[:1] == ["ps"] and broken == "ps":
    sys.exit("Cannot connect to the Docker daemon")
elif args[:1] == ["inspect"] and broken == "inspect":
    print("не JSON")
elif args[:1] == ["ps"]:
    everything = any(a.startswith("-") and "a" in a for a in args[1:])
    print("\n".join(c["Id"] for c in state if everything or c["State"]["Running"]))
elif args[:1] == ["inspect"]:
    print(json.dumps([c for c in state if c["Id"] in args[1:]]))
elif args[:1] == ["compose"] and args[1] == "-p" and args[3:] == ["down"]:
    with open(os.environ["FAKE_DOWN_LOG"], "a", encoding="utf-8") as f:
        f.write(args[2] + "\n")
    if args[2] in os.environ.get("FAKE_DOWN_FAIL", "").split():
        sys.exit("Error response from daemon: стенд не гасится")
    if args[2] not in os.environ.get("FAKE_DOWN_STUCK", "").split():
        with open(path, "w", encoding="utf-8") as f:
            json.dump([c for c in state if project(c) != args[2]], f)
else:
    sys.exit(f"подмена docker не знает команды: {args}")
PY

# runuser -u <пользователь> -- <команда>: сторож ходит в git от имени
# владельца копий, а менять пользователя может только root. В тесте — та же
# команда от себя.
cat > "$work/bin/runuser" <<'SH'
#!/usr/bin/env bash
shift 3
exec "$@"
SH

# Уборку Docker сторож зовёт после сноса копий — настоящую не запускаем.
printf '#!/bin/sh\nexit 0\n' > "$work/bin/vps-dev-docker-gc"
chmod +x "$work/bin/"*

# Откуда клонируются копии: у клона есть удалённый репозиторий, и чистый
# клон сторож считает сохранённым («коммиты не отправлены» — не про него).
git init -q -b main "$work/origin"
echo стенд > "$work/origin/README"
git -C "$work/origin" add README
git -C "$work/origin" -c user.name=test -c user.email=test@example.invalid commit -q -m init

# start <название случая>: чистая песочница — каталог стендов, пустой
# «/tmp», Docker без контейнеров и без поломок.
n=0
start() {
    n=$((n + 1))
    name=$1
    box="$work/$n"
    stands="$box/stands"
    mkdir -p "$stands" "$box/tmp" "$box/state" "$box/platform"
    echo '[]' > "$box/docker.json"
    : > "$box/down.log"
    : > "$box/out"
    fail='' stuck='' broken='' protected=''
}

# idle <путь>: все файлы — трёхдневной давности, дольше DISKGUARD_IDLE_HOURS.
idle() {
    find "$1" -exec touch -h -d '3 days ago' {} +
}

# copy <имя>: чистый клон в каталоге стендов, который три дня не трогали.
copy() {
    git clone -q "$work/origin" "$stands/$1"
    idle "$stands/$1"
}

# plain <имя>: каталог без git в корне, который три дня не трогали.
plain() {
    mkdir -p "$stands/$1"
    echo заметки > "$stands/$1/notes"
    idle "$stands/$1"
}

# container <проект> <рабочий каталог проекта> [каталог, подключённый томом]
# [когда запущен — по умолчанию три дня назад]
container() {
    jq --arg p "$1" --arg w "$2" --arg b "${3:-}" \
        --arg s "$(date -u -d "${4:-3 days ago}" +%Y-%m-%dT%H:%M:%S.000000000Z)" '. + [{
            Id: "c\(length)",
            State: {Running: true, StartedAt: $s},
            Config: {Labels: {
                "com.docker.compose.project": $p,
                "com.docker.compose.project.working_dir": $w}},
            Mounts: (if $b == "" then [] else [{Type: "bind", Source: $b}] end)
        }]' "$box/docker.json" > "$box/docker.json.new"
    mv "$box/docker.json.new" "$box/docker.json"
}

# guard [--dry-run]: проход сторожа по песочнице. Порог 101% — жёсткий
# проход по заполненности диска не начнётся, сколько бы ни было занято.
# Поломки (fail, stuck, broken) и защищённые проекты (protected) случай
# задаёт переменными до вызова.
guard() {
    PATH="$work/bin:$PATH" \
    FAKE_DOCKER_STATE="$box/docker.json" FAKE_DOWN_LOG="$box/down.log" \
    FAKE_DOWN_FAIL="$fail" FAKE_DOWN_STUCK="$stuck" FAKE_DOCKER_BROKEN="$broken" \
    DOCKERGC_PROTECTED_PROJECTS="$protected" \
    DISKGUARD_STANDS_DIRS="$stands" DISKGUARD_TMP_DIR="$box/tmp" \
    DISKGUARD_IDLE_HOURS=24 DISKGUARD_THRESHOLD_PERCENT=101 \
    DISKGUARD_DEPLOY_USER="$(id -un)" DISKGUARD_BIN_DIR="$work/bin" \
    DISKGUARD_LOG_FILE="$box/state/diskguard.log" DISKGUARD_NTFY_URL='' \
        python3 "$guard" "$@" > "$box/out" 2>&1 || echo "сторож упал: $?" >> "$box/out"
}

# Чего ждём после прохода. Каждая проверка — отдельная строка отказа.
flunk() {
    echo "  ✖ $name: $1"
    sed 's/^/      /' "$box/out"
    bad=1
}
gone()   { [ ! -e "$stands/$1" ] || flunk "копия $1 осталась"; }
stays()  { [ -d "$stands/$1" ] || flunk "копия $1 снесена"; }
downed() { [ "$(sort "$box/down.log" | xargs)" = "$1" ] || flunk "погашено «$(sort "$box/down.log" | xargs)», ждали «$1»"; }
says()   { grep -qF -- "$1" "$box/out" || flunk "в отчёте нет «$1»"; }
silent() { ! grep -qF -- "$1" "$box/out" || flunk "в отчёте есть «$1»"; }
logged() { grep -qsF -- "$1" "$box/state/diskguard.log" || flunk "в журнале нет «$1»"; }

start "простаивающая копия с контейнерами гасится и сносится"
copy a
container stand-a "$stands/a" "$stands/a"
container stand-a "$stands/a"
guard
downed "stand-a"; gone a; says "погашены проекты: stand-a"; logged "погашены проекты: stand-a"

start "проекты из вложенных папок копии гасятся все"
copy a
mkdir "$stands/a/platform"; idle "$stands/a"
container stand-a "$stands/a"
container stand-a-platform "$stands/a/platform"
guard
downed "stand-a stand-a-platform"; gone a; says "погашены проекты: stand-a, stand-a-platform"

start "простаивающая копия без контейнеров сносится, как раньше"
copy a
guard
downed ""; gone a

start "копия репозитория в /tmp гасится и сносится, прочее в /tmp не трогается"
git clone -q "$work/origin" "$box/tmp/repo"
mkdir "$box/tmp/junk"; idle "$box/tmp"
container stand-tmp "$box/tmp/repo"
guard
downed "stand-tmp"; says "$box/tmp/repo"; says "погашены проекты: stand-tmp"
[ ! -e "$box/tmp/repo" ] || flunk "копия в /tmp осталась"
[ -d "$box/tmp/junk" ] || flunk "снесён каталог /tmp без git"

start "копия с .stand-keep не трогается"
copy a
touch "$stands/a/.stand-keep"; idle "$stands/a"
container stand-a "$stands/a"
guard
downed ""; stays a

start "копия с незакоммиченным не трогается и не гасится, названа в журнале"
copy a
echo правка > "$stands/a/new.txt"; idle "$stands/a"
container stand-a "$stands/a"
guard --dry-run
downed ""; stays a; says "незакоммиченные правки"
guard
downed ""; stays a; logged "$stands/a (незакоммиченные правки)"

start "каталог без git с чистыми вложенными репозиториями сносится, запись о worktree снята"
plain pile
git clone -q "$work/origin" "$stands/pile/clone"
git -C "$work/origin" worktree add -q "$stands/pile/deep/wt" -b "wt-$n"
idle "$stands/pile"
guard
downed ""; gone pile
! grep -qF "$stands/pile" < <(git -C "$work/origin" worktree list) || flunk "запись о вложенном worktree осталась"

start "каталог без git с незакоммиченным во вложенном репозитории не трогается и не гасится"
plain pile
git clone -q "$work/origin" "$stands/pile/deep/clone"
echo правка > "$stands/pile/deep/clone/new.txt"; idle "$stands/pile"
container stand-pile "$stands/pile/deep/clone"
guard
downed ""; stays pile; says "$stands/pile (deep/clone: незакоммиченные правки)"

start "копия с недавними правками не трогается и не гасится"
copy a
touch "$stands/a/README"
container stand-a "$stands/a"
guard
downed ""; stays a

start "стенд, поднятый недавно, не гасится, хотя файлы давно не менялись"
copy a
container stand-a "$stands/a" "" "3 days ago"
container stand-a "$stands/a" "" "2 hours ago"
guard
downed ""; stays a

start "копия, в которой стоит процесс, не трогается и не гасится"
copy a
container stand-a "$stands/a"
(cd "$stands/a" && exec sleep 60) &
pid=$!
# Сторож узнаёт о процессе по /proc/<pid>/cwd — ждём, пока он туда встанет.
for _ in $(seq 100); do
    [ "/proc/$pid/cwd" -ef "$stands/a" ] && break
    sleep 0.05
done
[ "/proc/$pid/cwd" -ef "$stands/a" ] || flunk "процесс не встал в копию — случай ничего не проверил"
guard
kill "$pid"; wait "$pid" 2>/dev/null || true
downed ""; stays a

start "копия, подключённая томом к чужому проекту, пропускается"
copy lane
container contour-lane "$box/platform" "$stands/lane/app"
guard
downed ""; stays lane

start "копию держит том чужого проекта, подключённый через ссылку"
copy lane
ln -s "$stands/lane" "$box/link"
container contour-lane "$box/platform" "$box/link/app"
guard
downed ""; stays lane

start "свой проект не гасится, пока копию подключает томом чужой"
copy lane
container stand-lane "$stands/lane"
container contour-lane "$box/platform" "$stands/lane"
guard
downed ""; stays lane

start "проект, поднятый под тем же именем из другой папки, не гасится"
copy a
container contour "$stands/a"
container contour "$box/platform"
guard --dry-run
downed ""; stays a; says "проект contour поднят ещё и из $box/platform"
guard
downed ""; stays a

start "защищённый проект не гасится, даже когда весь поднят из копии"
copy a
container listate-contour "$stands/a"
container listate-contour "$stands/a"
protected="listate listate-contour"
guard --dry-run
downed ""; stays a; says "$stands/a (проект listate-contour защищён"
guard
downed ""; stays a; logged "$stands/a (проект listate-contour защищён"

# Снеси сторож такую копию — рабочий каталог проекта «исчез» бы, и уборка
# Docker следом сняла бы его контейнеры как осиротевшие.
start "проект, поднятый через ссылку из копии, — чужой: не гасится, копия остаётся и названа"
plain pile
ln -s "$box/platform" "$stands/pile/platform"; idle "$stands/pile"
container live "$stands/pile/platform"
guard --dry-run
downed ""; stays pile
says "$stands/pile (проект live поднят через ссылку из копии: $stands/pile/platform → $box/platform)"
guard
downed ""; stays pile; logged "проект live поднят через ссылку из копии"
[ -L "$stands/pile/platform" ] || flunk "ссылка из копии снесена"

start "том, подключённый через ссылку из копии, держит её: копия остаётся и названа"
plain pile
ln -s "$box/platform" "$stands/pile/data"; idle "$stands/pile"
container other "$box/platform" "$stands/pile/data/files"
guard
downed ""; stays pile
says "$stands/pile (том проекта other подключён через ссылку из копии: $stands/pile/data/files → $box/platform/files)"

start "свой проект не гасится, пока из копии через ссылку поднят чужой"
plain pile
ln -s "$box/platform" "$stands/pile/platform"; idle "$stands/pile"
container stand-pile "$stands/pile"
container live "$stands/pile/platform"
guard
downed ""; stays pile; says "проект live поднят через ссылку из копии"

start "Docker не ответил — копии не разбираются вовсе"
copy a
copy b
container stand-b "$stands/b"
broken="ps"
guard
downed ""; stays a; stays b; says "Docker не ответил"; logged "Docker не ответил"

start "Docker ответил не JSON — копии не разбираются вовсе"
copy a
container other "$box/platform"
broken=inspect
guard
downed ""; stays a; says "Docker не ответил"

start "после down Docker не ответил — копия остаётся"
copy a
container stand-a "$stands/a"
broken=after-down
guard
downed "stand-a"; stays a; says "$stands/a (после down Docker не ответил; погашены: stand-a)"

start "сбой down — копия остаётся и названа в отчёте"
copy a
container stand-a "$stands/a"
fail=stand-a
guard
downed "stand-a"; stays a; says "$stands/a (проект stand-a: "; says "стенд не гасится"; logged "$stands/a (проект stand-a: "

start "down ответил нулём, а контейнеры остались — копия остаётся"
copy a
container stand-a "$stands/a"
stuck=stand-a
guard
downed "stand-a"; stays a; says "$stands/a (после down остались контейнеры"

start "из двух проектов погас один — копия остаётся, погашенный назван"
copy a
mkdir "$stands/a/platform"; idle "$stands/a"
container stand-a "$stands/a"
container stand-a-platform "$stands/a/platform"
fail=stand-a-platform
guard
downed "stand-a stand-a-platform"; stays a; says "проект stand-a-platform: "; says "погашены: stand-a"

start "каталог не удалился — в снесённые не пишется, назван"
plain pile
mkdir "$stands/pile/locked"; echo x > "$stands/pile/locked/file"; idle "$stands/pile"
chmod a-w "$stands/pile/locked"
container stand-pile "$stands/pile"
# root удалит и из каталога без права записи — от него случай не воспроизвести.
if [ "$(id -u)" -ne 0 ]; then
    guard
    downed "stand-pile"; stays pile; silent "брошенные копии (не тронуты"
    says "$stands/pile (каталог не удалился; погашены: stand-pile)"; logged "каталог не удалился"
fi

start "чужие копии рядом не задеты"
copy a
copy b
touch "$stands/b/README"
container stand-a "$stands/a"
container stand-b "$stands/b"
guard
downed "stand-a"; gone a; stays b

start "--dry-run показывает, что погасил бы и снёс, ничего не трогая"
copy a
container stand-a "$stands/a"
guard --dry-run
downed ""; stays a
says "(dry-run) docker compose -p stand-a down"; says "(dry-run) rm -rf $stands/a"; says "погашены проекты: stand-a"
[ ! -e "$box/state/diskguard.log" ] || flunk "--dry-run написал в журнал"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ сторож диска: примеры сходятся (случаев: $n)"
