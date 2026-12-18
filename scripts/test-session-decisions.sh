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

# Совпадение строки и координат не разрешает переписывать произвольный код.
printf '%s\n' 'limit = 10' > src/example
cp src/example original
printf 'план\tsrc/example\t1\t1\tlimit = 10\tР2\n' > table.tsv
if python3 "$sample/../skills/docs-tidy/renumber.py" table.tsv --apply 2>error; then
    echo "  ✖ принята замена кода вместо ссылки" >&2
    exit 1
fi
grep -qF 'не ссылка на решение' error || { cat error >&2; exit 1; }
cmp original src/example
echo "  ✔ перенумерация не трогает произвольный код"
