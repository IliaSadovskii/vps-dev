#!/usr/bin/env bash
# Какие копии сторож диска (vps-dev-disk-guard) вправе снести. Копии рабочих
# мест Paseo (<корень Paseo>/<хеш проекта>/<имя>) — никогда: их убирает
# Paseo при архиве, сторож только считает их для отчёта. Прочие каталоги
# общего каталога копий — кандидаты целиком. Из кандидатов уходят только
# чистые git-копии: папка без git, с несохранённой работой во вложенной
# копии или с дампом базы остаётся. Том с данными — только уведомление.
# Всё во временном каталоге; docker и runuser поддельные, root не нужен.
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
    print("снести можно:", path.removeprefix(sys.argv[2] + "/"))
for path in mod.paseo_copies():
    print("копия Paseo:", path.removeprefix(sys.argv[2] + "/"))
EOF

cat > "$tmp/want" <<'EOF'
снести можно: app-t1
снести можно: group
копия Paseo: paseo/abc12345/add-report
копия Paseo: paseo/abc12345/fix-login
копия Paseo: paseo/def67890/try-it
EOF

if diff -u "$tmp/want" "$tmp/got"; then
    echo "  ✔ копии Paseo сторож не сносит, только считает; прочие каталоги — целиком"
else
    echo "  ✖ сторож судит не те копии (выше — ожидание против факта)"
    exit 1
fi

# ═══ Что из кандидатов действительно уходит ═══════════════════════════
mkdir "$tmp/bin" "$tmp/log"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/docker"
# runuser -u ПОЛЬЗОВАТЕЛЬ -- команда…
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$tmp/bin/runuser"
chmod +x "$tmp/bin/docker" "$tmp/bin/runuser"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main "$@"; }
g init -q --bare "$tmp/origin.git"
g init -q "$tmp/seed"
printf '*.dump\n*.sql\n.stand-keep\n' > "$tmp/seed/.gitignore"
g -C "$tmp/seed" add .gitignore
g -C "$tmp/seed" commit -qm seed
g -C "$tmp/seed" push -q "$tmp/origin.git" main

work="$tmp/work"
clone() { mkdir -p "$(dirname "$work/$1")"; g clone -q "$tmp/origin.git" "$work/$1"; }
clone clean                                             # чистая копия
clone group-clean/one; clone group-clean/two            # группа чистых копий
mkdir -p "$work/not-git"; echo x > "$work/not-git/data" # не git
clone nested-dirty/deep/copy                            # правка во вложенной копии
echo x > "$work/nested-dirty/deep/copy/new"
clone nested-loose/copy; echo x > "$work/nested-loose/notes" # файл мимо git
clone with-dump; echo x > "$work/with-dump/agency.dump" # дамп в .gitignore
clone with-sql; echo x > "$work/with-sql/base.sql"
clone marked; : > "$work/marked/.stand-keep"            # метка владельца
find "$work" -exec touch -h -d '3 days ago' {} +

guard_py() { # guard_py <<< код: mod — загруженный сторож
    PATH="$tmp/bin:$PATH" DISKGUARD_STANDS_DIRS="$work" DISKGUARD_TMP_DIR="$tmp/tmp" \
    DISKGUARD_DATA_MOUNTS="/proc" DISKGUARD_THRESHOLD_PERCENT=80 \
    DISKGUARD_DEPLOY_USER="$(id -un)" DISKGUARD_LOG_FILE="$tmp/log/diskguard.log" \
    python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
loader = SourceFileLoader("guard", sys.argv[1])
mod = module_from_spec(spec_from_loader("guard", loader))
loader.exec_module(mod)
exec(sys.stdin.read())
' "$guard"
}

guard_py > /dev/null <<'EOF'
mod.sweep_stands([])
EOF
got="$(find "$work" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' ')"
want="marked nested-dirty nested-loose not-git with-dump with-sql "
if [ "$got" != "$want" ]; then
    echo "  ✖ сторож снёс не то: ждали, что останутся «$want», остались «$got»"
    exit 1
fi
echo "  ✔ уходят только чистые git-копии; без git, с правками внутри, с дампом и с меткой — остаются"

# ═══ Том с данными: только уведомление ═════════════════════════════════
# /proc — заведомо точка монтирования; заполненность подставляем.
got="$(guard_py <<'EOF'
mod.usage = lambda path="/": (50, 1) if path == "/" else (95, 1)
mod.sweep_stands = lambda report: (False, [])
mod.call = lambda *a: print("уборка", *a) or []
mod.notify = lambda title, body, priority="default": print("уведомление", title.split(": ", 1)[1].split(",")[0])
mod.main()
mod.main()
EOF
)"
want="уведомление том /proc занят на 95% (порог 80%)"
if [ "$(grep -E '^(уведомление|уборка)' <<<"$got")" != "$want" ]; then
    echo "  ✖ том с данными: ждали одно уведомление без уборки, вышло: $got"
    exit 1
fi
echo "  ✔ полный том с данными — одно уведомление, уборка не зовётся"
