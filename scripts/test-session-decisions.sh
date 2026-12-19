#!/usr/bin/env bash
# Номер решения в коде запрещён, даже если у решения есть ADR.
set -euo pipefail

sample="$(cd "$(dirname "${BASH_SOURCE[0]}")/../session/sample" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -r -- "$tmp"' EXIT
cd "$tmp"
git init -q
mkdir -p src
cp -R "$sample/docs" .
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
echo "  ✔ ссылка на номер решения в коде поймана"
