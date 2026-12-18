#!/usr/bin/env bash
# Из корня проекта: scripts/check-decisions.sh [docs/decisions/README.md]
# Во всех текстах Git, кроме Markdown, отдельное слово «Р» с цифрами —
# ссылка на реестр. Для каждого номера нужна одна строка с одним адресом.
set -euo pipefail
export LC_ALL=C.UTF-8

registry="${1:-docs/decisions/README.md}"
dir=$(dirname "$registry")
declare -A decisions=()
row='^\|[[:space:]]*(Р[1-9][0-9]*) *\| *[^ |][^|]*\| *\[[^]]+\]\(([^ )|]+)\) *\| *(принято|заменено Р[1-9][0-9]*) *\| *$'
adr='^[0-9]+-[^/#]+\.md$'
rule='^(\.\./\.\./AGENTS|\.\./skeleton|\.\./rules/[^/#]+)\.md#[^/#]+$'
fail() { echo "✖ $*" >&2; exit 1; }

line=0
while IFS= read -r text || [[ -n "$text" ]]; do
    ((line+=1))
    [[ "$text" == '|'* && "$text" != '| № |'* && "$text" != '|---'* ]] || continue
    [[ "$text" =~ $row ]] || fail "$registry:$line: неверная строка реестра"
    id=${BASH_REMATCH[1]}
    target=${BASH_REMATCH[2]}
    state=${BASH_REMATCH[3]}
    [[ ! -v decisions[$id] ]] || fail "$registry:$line: повтор номера $id"
    decisions[$id]=$state

    [[ "$target" =~ $adr || "$target" =~ $rule ]] ||
        fail "$registry:$line: $id — нужна ссылка на ADR или строку правила"
    file="$dir/${target%%#*}"
    [[ -f "$file" ]] || fail "$registry:$line: $id — нет файла $target"
    if [[ "$target" == *'#'* ]]; then
        [[ $(grep -Fc -- "<a id=\"${target#*#}\"></a>" "$file") == 1 ]] ||
            fail "$registry:$line: $id — нужен один якорь $target"
    fi
done < "$registry"

for id in "${!decisions[@]}"; do
    current=$id
    chain=" "
    while [[ "${decisions[$current]}" != принято ]]; do
        [[ "$chain" != *" $current "* ]] || fail "$registry: цикл замен у $id"
        chain+="$current "
        current=${decisions[$current]#заменено }
        [[ -v decisions[$current] ]] || fail "$registry: $id — нет замены $current"
    done
done

# git grep возвращает 1 при пустой выборке. Остальные ошибки прерывают CI.
# Нули отделяют имя и номер строки даже в путях с пробелами и двоеточиями.
{
    git grep --no-color --untracked -nIzE 'Р[0-9]' -- . ':(exclude,icase)*.md' ||
        [[ $? == 1 ]]
} | {
    status=0
    ref='(^|[^[:alnum:]_])(Р[0-9]+)($|[^[:alnum:]_])'
    while IFS= read -r -d '' path && IFS= read -r -d '' line && IFS= read -r text; do
        while [[ "$text" =~ $ref ]]; do
            id=${BASH_REMATCH[2]}
            # Соседние ссылки могут делить разделитель.
            text=${BASH_REMATCH[3]}${text#*"${BASH_REMATCH[0]}"}
            if [[ ! -v decisions[$id] ]]; then
                echo "✖ $path:$line: $id — нет в $registry" >&2
                status=1
            elif [[ "${decisions[$id]}" != принято ]]; then
                echo "⚠ $path:$line: $id — ${decisions[$id]}" >&2
            fi
        done
    done
    exit "$status"
}
