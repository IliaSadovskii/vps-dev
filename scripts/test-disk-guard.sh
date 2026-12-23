#!/usr/bin/env bash
# Что сторож диска (vps-dev-disk-guard) вправе удалить. Копии рабочих мест
# Paseo (<корень Paseo>/<хеш проекта>/<имя>) — ничего: их убирает Paseo при
# архиве, сторож только считает их для отчёта. В прочих брошенных копиях —
# только игнорируемое git восстановимое; сами копии остаются всегда.
# Всё во временном каталоге; docker поддельный, root не нужен.
set -euo pipefail

guard="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/dockergc/files/vps-dev-disk-guard"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

stands="$tmp/stands"
mkdir -p "$stands/app-t1/.git" "$stands/group/copy-a/.git" "$stands/group/notes" \
         "$stands/paseo/abc12345/fix-login/.git" "$stands/paseo/abc12345/add-report/.git" \
         "$stands/paseo/def67890/try-it/.git" "$tmp/tmp"

DISKGUARD_STANDS_DIRS="$stands" DISKGUARD_PASEO_DIR="$stands/paseo" \
DISKGUARD_TMP_DIR="$tmp/tmp" DISKGUARD_DEPLOY_USER="$(id -un)" \
python3 -I - "$guard" "$stands" > "$tmp/got" <<'EOF'
import sys
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
loader = SourceFileLoader("guard", sys.argv[1])
mod = module_from_spec(spec_from_loader("guard", loader))
loader.exec_module(mod)
for path in mod.candidates():
    print("чистить можно:", path.removeprefix(sys.argv[2] + "/"))
for path in mod.paseo_copies():
    print("копия Paseo:", path.removeprefix(sys.argv[2] + "/"))
EOF

cat > "$tmp/want" <<'EOF'
чистить можно: app-t1
чистить можно: group
копия Paseo: paseo/abc12345/add-report
копия Paseo: paseo/abc12345/fix-login
копия Paseo: paseo/def67890/try-it
EOF

if diff -u "$tmp/want" "$tmp/got"; then
    echo "  ✔ копии Paseo сторож не чистит, только считает"
else
    echo "  ✖ сторож судит не те копии (выше — ожидание против факта)"
    exit 1
fi

# ═══ Что удаляется в брошенной копии ══════════════════════════════════
mkdir "$tmp/bin" "$tmp/log" "$tmp/outside"
# shellcheck disable=SC2016  # раскрывает поддельная команда, не этот скрипт
printf '#!/bin/sh\nexit ${FAKE_DOCKER_RC:-0}\n' > "$tmp/bin/docker"
for script in vps-dev-docker-gc vps-dev-cache-gc; do
    printf '#!/bin/sh\necho "%s $*" >> "%s"\n' "$script" "$tmp/calls" > "$tmp/bin/$script"
done
chmod +x "$tmp/bin/"*

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
g init -q --bare "$tmp/origin.git"
g init -q "$tmp/seed"
printf 'node_modules\n.next/\n.env\nstorage/\n' > "$tmp/seed/.gitignore"
mkdir -p "$tmp/seed/vendor" "$tmp/seed/.next"
echo own > "$tmp/seed/vendor/own.txt"
echo keep > "$tmp/seed/.next/tracked"
g -C "$tmp/seed" add -f .
g -C "$tmp/seed" commit -qm seed
g -C "$tmp/seed" push -q "$tmp/origin.git" main
echo x > "$tmp/outside/file"

work="$tmp/work"
modules() { mkdir -p "$work/$1/node_modules/pkg"; echo x > "$work/$1/node_modules/pkg/index.js"; }
clone() { mkdir -p "$(dirname "$work/$1")"; g clone -q "$tmp/origin.git" "$work/$1"; modules "$1"; }

clone full                        # .env и данные рядом с пакетами
echo S=1 > "$work/full/.env"
mkdir -p "$work/full/storage/data" "$work/full/storage/vendor" "$work/full/app/node_modules/x"
echo x > "$work/full/storage/data/base"
echo x > "$work/full/storage/vendor/photo"
clone unpushed                    # неотправленный коммит
g -C "$work/unpushed" commit -q --allow-empty -m local
clone group/copy                  # копия внутри папки окружения
clone broken; echo x > "$work/broken/.git/index"     # git отвечает ошибкой
clone inner; g init -q "$work/inner/node_modules/pkg" # свой репозиторий среди пакетов
clone linked; rm -r "$work/linked/node_modules"; ln -s "$tmp/outside" "$work/linked/node_modules"
clone marked; : > "$work/marked/.stand-keep"
modules not-git
find "$work" -exec touch -h -d '3 days ago' {} +
clone fresh                       # правили только что

guard_py() { # guard_py <<< код: mod — загруженный сторож
    PATH="$tmp/bin:$PATH" DISKGUARD_STANDS_DIRS="$work" DISKGUARD_TMP_DIR="$tmp/tmp" \
    DISKGUARD_DATA_MOUNTS="/proc" DISKGUARD_THRESHOLD_PERCENT=80 DISKGUARD_BIN_DIR="$tmp/bin" \
    DISKGUARD_DEPLOY_USER="$(id -un)" DISKGUARD_LOG_FILE="$tmp/log/diskguard.log" \
    python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
loader = SourceFileLoader("guard", sys.argv[1])
mod = module_from_spec(spec_from_loader("guard", loader))
loader.exec_module(mod)
mod.busy_paths = lambda: set()  # чужие процессы без root не видны
exec(sys.stdin.read())
' "$guard"
}
tree() { (cd "$work" && find . -path ./broken/.git -prune -o -path '*/.git/*' -prune -o -print | sort); }

tree > "$tmp/before"
FAKE_DOCKER_RC=1 guard_py > "$tmp/unsure" <<'EOF'
report = []
mod.clean_copies(report)
print("\n".join(report))
EOF
if ! tree | cmp -s "$tmp/before" - || ! grep -q "full не тронута.*docker" "$tmp/unsure"; then
    echo "  ✖ Docker не ответил, а копии тронуты или причина не названа: $(cat "$tmp/unsure")"
    exit 1
fi
echo "  ✔ Docker не ответил — ни одна копия не тронута, причина в журнале"

guard_py > "$tmp/report" <<'EOF'
report = []
mod.clean_copies(report)
print("\n".join(report))
EOF
tree > "$tmp/after"
cat > "$tmp/want" <<'EOF'
./full/app/node_modules
./full/app/node_modules/x
./full/node_modules
./full/node_modules/pkg
./full/node_modules/pkg/index.js
./group/copy/node_modules
./group/copy/node_modules/pkg
./group/copy/node_modules/pkg/index.js
./unpushed/node_modules
./unpushed/node_modules/pkg
./unpushed/node_modules/pkg/index.js
EOF
if ! diff -u "$tmp/want" <(comm -23 "$tmp/before" "$tmp/after") \
    || [ "$(g -C "$work/unpushed" log -1 --format=%s)" != local ] \
    || [ ! -e "$tmp/outside/file" ] || ! grep -q "broken не тронута" "$tmp/report"; then
    echo "  ✖ сторож удалил не то (выше — ожидание против факта): $(cat "$tmp/report")"
    exit 1
fi
echo "  ✔ удалены только игнорируемые пакеты; .env, storage, коммиты и копия с ошибкой git целы"

# ═══ Без уборки Docker её скрипты не зовутся ═══════════════════════════
for on in 0 1; do
    : > "$tmp/calls"
    DISKGUARD_DOCKERGC=$on guard_py > /dev/null <<'EOF'
mod.usage = lambda path="/": (95, 1) if path == "/" else (50, 1)
mod.top_dirs = lambda: ""
mod.main()
EOF
    want=""
    [ "$on" = 1 ] && want="vps-dev-docker-gc --hard vps-dev-cache-gc "
    if [ "$(tr -s '\n ' ' ' < "$tmp/calls")" != "$want" ]; then
        echo "  ✖ dockergc=$on, корень полон: ждали «$want», позваны: $(cat "$tmp/calls")"
        exit 1
    fi
done
echo "  ✔ корень полон: без dockergc сторож не зовёт уборку Docker и кэшей, с ним — зовёт"

# ═══ Том с данными: только уведомление ═════════════════════════════════
# /proc — заведомо точка монтирования; заполненность подставляем.
got="$(DISKGUARD_DOCKERGC=1 guard_py <<'EOF'
mod.clean_copies = lambda report: None
mod.call = lambda *a: print("уборка", *a) or []
mod.notify = lambda title, body, priority="default": print("уведомление", title.split(": ", 1)[1].split(",")[0]) or True
for free in (15, 14, 13, 40, 14):
    mod.usage = lambda path="/": (50, 1) if path == "/" else (100 - free, 1)
    mod.main()
EOF
)"
want="уведомление на томе /proc осталось 14% (порог 15%)
уведомление на томе /proc осталось 14% (порог 15%)"
if [ "$(grep -E '^(уведомление|уборка)' <<<"$got")" != "$want" ]; then
    echo "  ✖ том с данными: ждали уведомление, паузу и новое после восстановления, вышло: $got"
    exit 1
fi
echo "  ✔ полный том с данными — одно уведомление до восстановления, уборка не зовётся"
