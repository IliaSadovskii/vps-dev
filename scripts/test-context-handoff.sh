#!/usr/bin/env bash
# Примеры решений хука context-handoff: кому напоминать о передаче, а кому нет
# (план paseo-process, Р5а). Напоминает субагенту Claude Code и исполнителю,
# запущенному агентом Paseo (профиль «исполнитель» задаёт ему переменную
# VPS_DEV_AGENT_ROLE=executor); мастеру и ревьюеру — нет. Журналы и каталог
# отметок — свои, временные: настоящий ~/.cache не трогается.
set -euo pipefail

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/context-handoff"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

limit=1000
step=500
session="$tmp/projects/p/sess-1"
mkdir -p "$session/subagents"

# usage <файл> <размер>: дописать в журнал ход assistant с таким контекстом
usage() {
    printf '{"type":"user","message":{"content":"x"}}\n' >> "$1"
    printf '{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":%d,"cache_creation_input_tokens":0}}}\n' "$(($2 - 5))" >> "$1"
}

bad=0
count=0

# run <ожидание: silent|remind|again> <роль из окружения или -> <JSON входа> [аргументы]
run() {
    local want=$1 role=$2 input=$3 out got
    shift 3
    count=$((count + 1))
    local -a env=(HOME="$tmp/home")
    [ "$role" = - ] || env+=(VPS_DEV_AGENT_ROLE="$role")
    out=$(printf '%s' "$input" | env -u VPS_DEV_AGENT_ROLE "${env[@]}" "$hook" "$@" 2>&1) || {
        echo "  ✖ хук вышел не с нулём: $input"; bad=1; return; }
    if [ -z "$out" ]; then
        got=silent
    elif jq -e '.hookSpecificOutput.additionalContext | test("нужен преемник") and test("закоммить")' <<<"$out" >/dev/null 2>&1; then
        if jq -e '.hookSpecificOutput.additionalContext | test("повторно")' <<<"$out" >/dev/null; then got=again; else got=remind; fi
    else
        got="непонятный вывод: $out"
    fi
    if [ "$got" != "$want" ]; then
        echo "  ✖ ждали $want, вышло $got: роль $role, вход $input"
        bad=1
    fi
}

sub() { jq -nc --arg t "$session.jsonl" --arg id "$1" --arg ty "$2" \
    '{hook_event_name: "PostToolBatch", session_id: "sess-1", transcript_path: $t, agent_id: $id, agent_type: $ty}'; }
main() { jq -nc --arg t "$tmp/projects/p/$1.jsonl" --arg s "$1" \
    '{hook_event_name: "PostToolBatch", session_id: $s, transcript_path: $t}'; }

# ═══ Субагент Claude Code — как раньше ═════════════════════════════════════

usage "$session/subagents/agent-a1.jsonl" 900
run silent - "$(sub a1 general-purpose)" "$limit" "$step"
usage "$session/subagents/agent-a1.jsonl" 1200
run remind - "$(sub a1 general-purpose)" "$limit" "$step"
# Тот же размер и рост меньше шага — молчит; рост на шаг — повторно
run silent - "$(sub a1 general-purpose)" "$limit" "$step"
usage "$session/subagents/agent-a1.jsonl" 1600
run silent - "$(sub a1 general-purpose)" "$limit" "$step"
usage "$session/subagents/agent-a1.jsonl" 1800
run again - "$(sub a1 general-purpose)" "$limit" "$step"
# Короткоживущие типы молчат
usage "$session/subagents/agent-e1.jsonl" 5000
run silent - "$(sub e1 Explore)" "$limit" "$step"
run silent - "$(sub e1 fork)" "$limit" "$step"
# Ревьюер и исследователь — не исполнители: им передача не нужна (Р5а)
run silent - "$(sub e1 reviewer)" "$limit" "$step"
run silent - "$(sub e1 researcher)" "$limit" "$step"
run silent executor "$(sub e1 reviewer)" "$limit" "$step"
# Субагент внутри исполнителя Paseo — по своему журналу, как любой субагент
usage "$session/subagents/agent-a2.jsonl" 1200
run remind executor "$(sub a2 general-purpose)" "$limit" "$step"

# ═══ Основная сессия ═══════════════════════════════════════════════════════

# Мастер (роли в окружении нет) и ревьюер Paseo — молчит при любом размере
usage "$tmp/projects/p/master.jsonl" 5000
run silent - "$(main master)" "$limit" "$step"
usage "$tmp/projects/p/reviewer.jsonl" 5000
run silent reviewer "$(main reviewer)" "$limit" "$step"
# Исполнитель Paseo — по журналу самой сессии
usage "$tmp/projects/p/exec.jsonl" 900
run silent executor "$(main exec)" "$limit" "$step"
usage "$tmp/projects/p/exec.jsonl" 1100
run remind executor "$(main exec)" "$limit" "$step"
run silent executor "$(main exec)" "$limit" "$step"
usage "$tmp/projects/p/exec.jsonl" 1700
run again executor "$(main exec)" "$limit" "$step"
# Автосжатие: контекст упал ниже порога и вырос снова — отсчёт заново
usage "$tmp/projects/p/exec.jsonl" 300
run silent executor "$(main exec)" "$limit" "$step"
usage "$tmp/projects/p/exec.jsonl" 1050
run remind executor "$(main exec)" "$limit" "$step"
# Странный идентификатор сессии и нет журнала — тихо
run silent executor "$(main '../x')" "$limit" "$step"
run silent executor "$(main nojournal)" "$limit" "$step"

# ═══ Сбои — тихий выход 0 ══════════════════════════════════════════════════

usage "$tmp/projects/p/exec2.jsonl" 5000
run silent executor "$(main exec2)" "$limit"
run silent executor "$(main exec2)" "$limit" 0
run silent executor "не JSON" "$limit" "$step"
run silent executor "" "$limit" "$step"

if [ "$bad" -ne 0 ]; then
    exit 1
fi
echo "  ✔ context-handoff: примеры сходятся ($count)"
