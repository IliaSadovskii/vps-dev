#!/usr/bin/env bash
# Сторож различает ссылки на решения, обычный текст и строки интерфейса.
set -euo pipefail

sample="$(cd "$(dirname "${BASH_SOURCE[0]}")/../session/sample" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
cd "$tmp"
git init -q
mkdir -p src lang/ru
cp -R "$sample/docs" "$sample/scripts" .
printf '%s\n' '// Д1 — согласно п. 3 договора, номер 5.' > src/terms
printf '%s\n' 'route = "Маршрут Р5"' > lang/ru/routes
git add -- src/terms lang/ru/routes
"$sample/scripts/check-decisions.sh"

printf '%s\n' '// См. Р1.' > src/example
git add -- src/example

if output=$("$sample/scripts/check-decisions.sh" 2>&1); then
    echo "  ✖ сторож пропустил ссылку на решение в коде" >&2
    exit 1
fi
if [[ "$output" != *"src/example:1:"*"Р1"* ]]; then
    printf '  ✖ нет указания на ссылку в коде\n%s\n' "$output" >&2
    exit 1
fi
echo "  ✔ ссылка в коде поймана, текст договора и строка интерфейса прошли"
