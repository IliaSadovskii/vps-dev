#!/usr/bin/env bash
# Примеры ответов пробы hook-probe для хука context-handoff: сколько свежих
# журналов пробуется и какое слово в ответе. HOME и журналы субагентов — во
# временном каталоге, живые не читаются; хук — из репозитория.
set -euo pipefail

files="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files"
probe="$files/hook-probe"
hook="$files/context-handoff"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bad=0
now="$(date +%s)"

# Годный журнал — запись assistant с usage. Неудачный — слово "usage" в
# журнале есть (проба его берёт), а записи assistant с usage нет. Пустой —
# субагент ещё не ответил, слова usage нет: такой проба не берёт вовсе.
good='{"type":"assistant","message":{"usage":{"input_tokens":7,"cache_read_input_tokens":0}}}'
fail='{"type":"user","message":{"content":[{"type":"tool_result","usage":{"input_tokens":7}}]}}'
empty='{"type":"user","message":{"content":"Сделай кусок"}}'

# journal <случай> <возраст в минутах> <содержимое> [сессия] — журнал
# субагента; имя — по возрасту, свежесть — временем правки файла.
journal() {
    local dir="$tmp/$1/.claude/projects/-proj/${4:-s1}/subagents"
    mkdir -p "$dir"
    printf '%s\n' "$3" > "$dir/agent-a$2.jsonl"
    touch -d "@$(( now - $2 * 60 ))" "$dir/agent-a$2.jsonl"
}

# check <случай> <слово ответа> [хвост ответа] — проба на HOME случая.
check() {
    local got rc=0
    got="$("$probe" context-handoff "${HOOK:-$hook}" "$tmp/$1" 2>&1)" || rc=$?
    if [ "$rc" != 0 ] || [[ "$got" != "$2: "* ]] || [[ "$got" != *"${3:-}" ]] || [[ "$got" == *$'\n'* ]]; then
        echo "  ✖ $1: ждали «$2: …${3:-}», вышло (код $rc): $got"
        bad=1
    fi
}

# Свежайший неудачный, второй годный — хук жив
journal second 1 "$fail"
journal second 2 "$good"
check second ok "/subagents/agent-a2.jsonl"

# Годный только третий — ещё пробуем
journal third 1 "$fail"
journal third 2 "$fail"
journal third 3 "$good"
check third ok "/subagents/agent-a3.jsonl"

# Все три неудачные — сигнал, в ответе все три
journal three 1 "$fail"
journal three 2 "$fail"
journal three 3 "$fail"
check three silent "agent-a1.jsonl, $tmp/three/.claude/projects/-proj/s1/subagents/agent-a2.jsonl, $tmp/three/.claude/projects/-proj/s1/subagents/agent-a3.jsonl"

# Годный только четвёртый по свежести — берём три, сигнал
journal fourth 1 "$fail"
journal fourth 2 "$fail"
journal fourth 3 "$fail"
journal fourth 4 "$good"
check fourth silent "/subagents/agent-a3.jsonl"

# Неудачный один, других нет — сигнал
journal single 1 "$fail"
check single silent "/subagents/agent-a1.jsonl"

# Журналы без слова usage в счёт трёх не идут
journal unanswered 1 "$empty"
journal unanswered 2 "$empty"
journal unanswered 3 "$empty"
journal unanswered 4 "$fail"
journal unanswered 5 "$good"
check unanswered ok "/subagents/agent-a5.jsonl"

# Свежесть — по времени правки, а не по сессии или имени
journal sessions 5 "$fail" s1
journal sessions 1 "$fail" s2
journal sessions 3 "$fail" s3
journal sessions 2 "$good" s1
check sessions ok "/s1/subagents/agent-a2.jsonl"

# Ни в одном журнале за неделю нет usage — сигнал, как и раньше
journal nousage 1 "$empty"
check nousage silent

# Журналов нет — проверить нечем
mkdir -p "$tmp/none/.claude/projects"
check none skip

# Журнал старше недели — проверить нечем
journal old $(( 8 * 24 * 60 )) "$good"
check old skip

# Сессии есть, а журналов субагентов нет — раскладка поменялась
mkdir -p "$tmp/moved/.claude/projects/-proj"
printf '%s\n' "$good" > "$tmp/moved/.claude/projects/-proj/s1.jsonl"
check moved moved

# Хука нет — проверить нечем
HOOK="$tmp/no-such-hook" check second skip

# Хук, который молчит всегда, — сигнал и на годных журналах
printf '#!/bin/sh\ncat >/dev/null\n' > "$tmp/mute"
chmod +x "$tmp/mute"
HOOK="$tmp/mute" check second silent "/subagents/agent-a2.jsonl"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ проба хуков: примеры сходятся"
