#!/usr/bin/env bash
# Ссылка в коде есть, а строки с таким номером в реестре нет.
set -euo pipefail

sample="$(cd "$(dirname "${BASH_SOURCE[0]}")/../session/sample" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
cd "$tmp"
git init -q
mkdir -p src
cp -R "$sample/docs" .
printf '%s\n' '// См. Р1 и Р987654.' > src/example
git add -- src/example

if output=$("$sample/scripts/check-decisions.sh" 2>&1); then
    echo "  ✖ сторож пропустил Р987654" >&2
    exit 1
fi
if [[ "$output" != *"src/example:1: Р987654"* ]]; then
    printf '  ✖ нет указания на висячий номер в коде\n%s\n' "$output" >&2
    exit 1
fi
echo "  ✔ номер без строки в реестре пойман"
