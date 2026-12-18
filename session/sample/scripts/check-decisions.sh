#!/usr/bin/env bash
# Из корня проекта: scripts/check-decisions.sh [docs/decisions/README.md]
# В коде и тестах отдельное слово «Р» с цифрами — ссылка на реестр.
# DECISIONS_BASE — SHA базы PR. В CI нужна история до этой базы.
# DECISIONS_EXCLUDE_FILE — файл исключений, по одной маске Git glob на строку.
set -euo pipefail
export LC_ALL=C.UTF-8

registry="${1:-docs/decisions/README.md}"
dir=$(dirname "$registry")
declare -A decisions=() previous=()
counter='^Последний выданный номер: Р(0|[1-9][0-9]*)$'
last=
in_registry=false
row='^\|[[:space:]]*(Р[1-9][0-9]*) *\| *[^ |][^|]*\| *\[[^]]+\]\(([^ )|]+)\) *\| *(принято|заменено Р[1-9][0-9]*) *\| *$'
adr='^[0-9]+-[^/#]+\.md$'
rule='^(\.\./\.\./AGENTS|\.\./skeleton|\.\./rules/[^/#]+)\.md#[^/#]+$'
fail() { echo "✖ $*" >&2; exit 1; }

line=0
while IFS= read -r text || [[ -n "$text" ]]; do
    ((line+=1))
    if [[ "$text" == '## '* ]]; then
        in_registry=false
        if [[ "$text" == '## Реестр номеров' ]]; then in_registry=true; fi
    fi
    [[ "$in_registry" == true ]] || continue
    if [[ "$text" =~ $counter ]]; then
        [[ -z "$last" ]] || fail "$registry:$line: повтор счётчика"
        last=${BASH_REMATCH[1]}
        continue
    fi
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

[[ -n "$last" ]] || fail "$registry: нет счётчика в разделе «Реестр номеров»"

# При локальной правке сравниваем с HEAD, после коммита — с предыдущей
# версией реестра. В CI сравниваем с базой всего PR.
base=${DECISIONS_BASE:-}
if [[ -n "$base" ]]; then
    git rev-parse --verify --quiet "$base^{commit}" >/dev/null || fail "нет базы $base"
elif git rev-parse --verify --quiet HEAD >/dev/null; then
    if git diff --quiet HEAD -- "$registry"; then
        base=$(git log -2 --format=%H -- "$registry" | sed -n '2p')
    else
        base=HEAD
    fi
fi
before=0
path=$(git -c core.quotePath=false ls-files --full-name -- "$registry")
if [[ -n "$base" && -n "$path" ]] && git cat-file -e "$base:$path" 2>/dev/null; then
    old=$(git show "$base:$path")
    while IFS= read -r text; do
        if [[ "$text" =~ $counter ]]; then before=${BASH_REMATCH[1]}; fi
        if [[ "$text" =~ $row ]]; then previous[${BASH_REMATCH[1]}]=1; fi
    done <<< "$old"
fi
(( last >= before )) || fail "$registry: счётчик уменьшен с Р$before до Р$last"
for id in "${!decisions[@]}"; do
    number=${id#Р}
    (( number <= last )) || fail "$registry: $id выше последнего выданного номера Р$last"
    if (( number <= before )) && [[ ! -v previous[$id] ]]; then
        fail "$registry: повторная выдача $id"
    fi
    current=$id
    chain=" "
    while [[ "${decisions[$current]}" != принято ]]; do
        [[ "$chain" != *" $current "* ]] || fail "$registry: цикл замен у $id"
        chain+="$current "
        current=${decisions[$current]#заменено }
        [[ -v decisions[$current] ]] || fail "$registry: $id — нет замены $current"
    done
done

# Текстовые данные могут содержать такие же обозначения, как решения.
exclude=()
for mask in '**/*.md' '**/*.sql' '**/migration/**' '**/migrations/**' \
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

# git grep возвращает 1 при пустой выборке. Остальные ошибки прерывают CI.
# Нули отделяют имя и номер строки даже в путях с пробелами и двоеточиями.
{
    git grep --no-color --untracked -nIzE 'Р[0-9]' -- . "${exclude[@]}" ||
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
