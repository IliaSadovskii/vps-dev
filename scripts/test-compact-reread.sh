#!/usr/bin/env bash
# Примеры решений хука compact-reread: кому после сжатия напомнить перечитать
# master.md и review.md. Основной сессии после сжатия — да; субагенту, другому
# source, кривому входу и без аргумента — тишина и выход 0.
set -euo pipefail

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/compact-reread"
dir=/var/lib/vps-dev/style/work
bad=0
count=0

# run <ожидание: silent|remind> <вход> [аргументы]
run() {
    local want=$1 input=$2 out got
    shift 2
    count=$((count + 1))
    out=$(printf '%s' "$input" | "$hook" "$@" 2>&1) || {
        echo "  ✖ хук вышел не с нулём: $input"; bad=1; return; }
    if [ -z "$out" ]; then
        got=silent
    elif jq -e --arg d "$dir" '.hookSpecificOutput.hookEventName == "SessionStart"
            and (.hookSpecificOutput.additionalContext
                 | contains($d + "/master.md") and contains($d + "/review.md"))' <<<"$out" >/dev/null 2>&1; then
        got=remind
    else
        got="непонятный вывод: $out"
    fi
    if [ "$got" != "$want" ]; then
        echo "  ✖ ждали $want, вышло $got: вход $input, аргументы $*"
        bad=1
    fi
}

start() { jq -nc --arg s "$1" '{hook_event_name: "SessionStart", session_id: "s1", source: $s}'; }

run remind "$(start compact)" "$dir"
run remind "$(start compact)" "$dir/"
for source in startup resume clear fork; do
    run silent "$(start "$source")" "$dir"
done
run silent "$(jq -nc '{hook_event_name: "SessionStart", source: "compact", agent_id: "a1", agent_type: "general-purpose"}')" "$dir"
run silent "$(start compact)"
run silent "$(start compact)" relative/path
run silent 'не json' "$dir"
run silent '[]' "$dir"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ решений: $count"
