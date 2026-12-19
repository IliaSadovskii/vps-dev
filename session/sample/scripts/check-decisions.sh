#!/usr/bin/env bash
# Из корня проекта: scripts/check-decisions.sh
# DECISIONS_PATTERN — шаблон проекта (git grep -E), DECISIONS_EXCLUDE_FILE —
# файл исключений с одной маской Git glob от корня на строку.
set -euo pipefail
export LC_ALL=C.UTF-8

default='(^|[^[:alnum:]_])((Р|р)[ -]?[0-9]+([^[:alnum:]_]|$)|docs[/]plans/|plan-[^[:space:]/]*\.md([^[:alnum:]_]|$))'
pattern=${DECISIONS_PATTERN:-$default}

# Текстовые данные могут содержать такие же обозначения, как решения.
exclude=()
for mask in '**/*.md' '**/*.sql' '**/migration/**' '**/migrations/**' \
        '**/lang/**' '**/locales/**' '**/*.po' '**/i18n/**' '**/i18n.*' \
        '**/seed/**' '**/seeds/**' '**/seeder/**' '**/seeders/**' '**/seeds.*' '**/seed.*' \
        '**/fixture/**' '**/fixtures/**' '**/__fixtures__/**' '**/*.fixture.*' '**/fixtures.*'; do
    exclude+=(":(exclude,icase,glob)$mask")
done
ignore=${DECISIONS_EXCLUDE_FILE:-scripts/check-decisions.exclude}
if [[ -f "$ignore" || -n "${DECISIONS_EXCLUDE_FILE:-}" ]]; then
    while IFS= read -r mask || [[ -n "$mask" ]]; do
        [[ -z "$mask" || "$mask" == '#'* ]] && continue
        exclude+=(":(exclude,glob)$mask")
    done < "$ignore"
fi

# Совпадение — ошибка, отсутствие совпадений (код 1) — успех.
if git -c core.quotePath=false grep --no-color --untracked -nIoE -e "$pattern" -- . "${exclude[@]}"; then
    echo "✖ В коде и тестах не ссылайся на номера решений и планы. Коротко объясни причину на месте." >&2
    exit 1
else
    status=$?
    [[ "$status" == 1 ]] || exit "$status"
fi
