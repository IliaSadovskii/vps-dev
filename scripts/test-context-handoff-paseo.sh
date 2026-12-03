#!/usr/bin/env bash
# Примеры решений наблюдателя `context-handoff paseo`: кому из агентов Paseo
# написать о передаче и как (план paseo-process, Р5а). Пишет исполнителю —
# агенту с меткой vps-dev.role=executor любого провайдера — один раз, когда
# занятый контекст дорос до порога; идущему ходу — steer, без дела — queue.
# paseo и paseo-agent-usage подменены: список агентов — JSON из файла,
# отправка только записывается. Каталог отметок — временный HOME.
set -euo pipefail

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/context-handoff"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/home"
cat > "$tmp/bin/paseo" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    status)
        [ -z "${FAKE_STATUS_FAIL:-}" ] || { echo "daemon not running" >&2; exit 1; }
        echo '{"listen": "127.0.0.1:9", "localDaemon": "running"}' ;;
    send)
        shift
        # Строкой JSON-массива; в тексте напоминания переводов строки нет
        printf '%s\n' "$@" | jq -Rsc 'split("\n")[:-1]' >> "$FAKE_SENT"
        [ -z "${FAKE_SEND_FAIL:-}" ] || { echo "send failed" >&2; exit 1; }
        echo '{}' ;;
    *) echo "fake paseo: $*" >&2; exit 3 ;;
esac
EOF
cat > "$tmp/bin/paseo-agent-usage" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "127.0.0.1:9" ] || { echo "fake paseo-agent-usage: адрес $*" >&2; exit 3; }
cat "$FAKE_AGENTS"
EOF
chmod +x "$tmp/bin/paseo" "$tmp/bin/paseo-agent-usage"

limit=500000
bad=0
count=0

# agent <id> <провайдер> <статус> <роль или -> <занято: число|none|empty|string> [archived]
agent() {
    jq -nc --arg id "$1" --arg p "$2" --arg st "$3" --arg role "$4" --arg used "$5" --arg arch "${6:-}" '{
        id: $id, provider: $p, status: $st,
        labels: (if $role == "-" then {} else {"vps-dev.role": $role} end),
        archivedAt: (if $arch == "" then null else "2026-12-03T10:00:00.000Z" end),
        lastUsage: (if $used == "none" then null
                    elif $used == "empty" then {inputTokens: 5}
                    elif $used == "string" then {contextWindowUsedTokens: "600000"}
                    else {contextWindowUsedTokens: ($used | tonumber), contextWindowMaxTokens: 1000000} end)}'
}

agents() { jq -s . > "$tmp/agents.json"; }

# run <ожидаемый код> <ожидаемые отправки «id поведение», через пробел, или -> [env…]
run() {
    local want_rc=$1 want=$2 rc=0 got
    shift 2
    count=$((count + 1))
    : > "$tmp/sent"
    env -i PATH="$tmp/bin:/usr/bin:/bin" HOME="$tmp/home" FAKE_AGENTS="$tmp/agents.json" \
        FAKE_SENT="$tmp/sent" "$@" "$hook" paseo "$limit" > "$tmp/out" 2>&1 || rc=$?
    got=$(jq -r '"\(.[0]) \(.[2])"' "$tmp/sent" | sort | paste -sd' ')
    [ -n "$got" ] || got=-
    if [ "$rc" != "$want_rc" ] || [ "$got" != "$want" ]; then
        echo "  ✖ пример $count: ждали код $want_rc и «$want», вышло $rc и «$got»"
        sed 's/^/      /' "$tmp/out"
        bad=1
    fi
    # Каждое сообщение — текст напоминания хука, с размером и порогом
    if [ -s "$tmp/sent" ] && ! jq -se 'all(.[]; .[1] == "--behavior" and .[3] == "--no-wait"
            and .[4] == "--prompt" and (.[5]
                | test("^context-handoff: твой контекст — [0-9]+k токенов \\(порог 500k\\)\\. ")
                  and test("нужен преемник") and test("закоммить")))' "$tmp/sent" >/dev/null; then
        echo "  ✖ пример $count: не тот вид отправки: $(cat "$tmp/sent")"
        bad=1
    fi
}

# ═══ Кому и как ════════════════════════════════════════════════════════════

{
    agent c1 claude running executor 600000      # исполнитель Claude в ходе — steer
    agent x1 codex idle executor 700000          # исполнитель Codex без дела — queue
    agent t1 codex running executor 500000       # ровно порог — уже пора
    agent b1 claude running executor 499999      # чуть ниже — рано
    agent m1 claude running - 900000             # мастер: метки нет
    agent r1 claude running reviewer 900000      # ревьюер: метка не та
    agent u1 codex running executor none         # провайдер размер не сообщил
    agent u2 claude idle executor empty
    agent u3 claude idle executor string
    agent a1 claude idle executor 900000 archived
    agent s1 claude closed executor 900000
    agent e1 codex error executor 900000
    agent i1 opencode initializing executor 900000
    agent '../x' claude running executor 900000  # странный id
} | agents
run 0 "c1 steer t1 steer x1 queue"
grep -q "c1 (claude, 600k) — напомнил, steer" "$tmp/out" \
    || { echo "  ✖ нет строки о напоминании в выводе: $(cat "$tmp/out")"; bad=1; }

# Однократность: тот же список и рост контекста — больше не пишет
run 0 -
{
    agent c1 claude running executor 950000
    agent x1 codex running executor 990000
    agent t1 codex idle executor 600000
} | agents
run 0 -

# Новый исполнитель дорос до порога — ему одному
{
    agent c1 claude running executor 950000
    agent c2 claude idle executor 510000
} | agents
run 0 "c2 queue"

# ═══ Сбои ══════════════════════════════════════════════════════════════════

# Отправка не прошла — код 1, отметки нет, следующий прогон пробует снова
agent f1 codex running executor 800000 | agents
run 1 "f1 steer" FAKE_SEND_FAIL=1
run 0 "f1 steer"
run 0 -

# Демон недоступен, ответ не тот, пустой список, кривые аргументы
run 1 - FAKE_STATUS_FAIL=1
echo '{"agents": []}' > "$tmp/agents.json"
run 1 -
echo '[]' > "$tmp/agents.json"
run 0 -
for args in "" "0" "abc" "1 2"; do
    count=$((count + 1))
    rc=0
    # shellcheck disable=SC2086 # аргументы — нарочно словами
    env -i PATH="$tmp/bin:/usr/bin:/bin" HOME="$tmp/home" "$hook" paseo $args >/dev/null 2>&1 || rc=$?
    [ "$rc" = 2 ] || { echo "  ✖ аргументы «$args»: ждали код 2, вышло $rc"; bad=1; }
done

if [ "$bad" -ne 0 ]; then
    exit 1
fi
echo "  ✔ context-handoff paseo: примеры сходятся ($count)"
