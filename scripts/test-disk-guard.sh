#!/usr/bin/env bash
# Какие копии сторож диска (vps-dev-disk-guard) вправе снести. Копии рабочих
# мест Paseo (<корень Paseo>/<хеш проекта>/<имя>) — никогда: их убирает
# Paseo при архиве, сторож только считает их для отчёта. Прочие каталоги
# общего каталога копий — кандидаты целиком, как раньше. Сносить здесь
# ничего не нужно: проверяются списки, без Docker, git и root.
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
