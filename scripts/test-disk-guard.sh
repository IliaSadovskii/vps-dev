#!/usr/bin/env bash
# Какие копии сторож диска (vps-dev-disk-guard) судит по отдельности.
# Копии рабочих мест Paseo лежат в <корень Paseo>/<хеш проекта>/<имя> —
# сторож судит каждую, а не каталог проекта целиком; прочие каталоги общего
# каталога копий — целиком, как раньше. Сносить здесь ничего не нужно:
# проверяется только список кандидатов, без Docker, git и root.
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
    print(path.removeprefix(sys.argv[2] + "/"))
EOF

cat > "$tmp/want" <<'EOF'
app-t1
group
paseo/abc12345/add-report
paseo/abc12345/fix-login
paseo/def67890/try-it
EOF

if diff -u "$tmp/want" "$tmp/got"; then
    echo "  ✔ копии Paseo — каждая отдельно, прочие каталоги — целиком"
else
    echo "  ✖ сторож судит не те копии (выше — ожидание против факта)"
    exit 1
fi
