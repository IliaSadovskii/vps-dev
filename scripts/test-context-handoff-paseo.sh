#!/usr/bin/env bash
# Примеры решений наблюдателя `context-handoff paseo`: кому из агентов Paseo
# написать о передаче и как. Пишет исполнителю —
# агенту с меткой vps-dev.role=executor любого провайдера — в идущий ход
# (steer), когда занятый контекст дорос до порога: 500 тыс. или 80% окна
# модели, если окно меньше. Без дела — не пишет, пока не заработает.
# Доставку проверяет по ленте агента: steer потерялся (ход сменился, а
# после напоминания агент ничего не сказал) — повторяет, всего не больше 3
# раз. paseo и paseo-agent-usage подменены: агенты и лента — JSON из файлов,
# отправка только записывается. Каталог отметок — временный HOME.
set -euo pipefail

hook="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files/context-handoff"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/home" "$tmp/logs"
state="$tmp/home/.cache/context-handoff"
cat > "$tmp/bin/paseo" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    status)
        [ -z "${FAKE_STATUS_FAIL:-}" ] || { echo "daemon not running" >&2; exit 1; }
        echo '{"listen": "127.0.0.1:9", "ownerEndpoint": "/run/owner.sock", "localDaemon": "running"}' ;;
    send)
        shift
        # Строкой JSON-массива; в тексте напоминания переводов строки нет
        printf '%s\n' "$@" | jq -Rsc 'split("\n")[:-1]' >> "$FAKE_SENT"
        [ -z "${FAKE_SEND_FAIL:-}" ] || { echo "send failed" >&2; exit 1; }
        echo '{}' ;;
    logs)
        [ "$3" = --json ] && [ "$4" = --since ] && [[ "$5" =~ ^20[0-9-]+T[0-9:]+Z$ ]] \
            || { echo "fake paseo logs: $*" >&2; exit 3; }
        if [ -f "$FAKE_LOGS/$2.json" ]; then cat "$FAKE_LOGS/$2.json"; else echo '{"items": []}'; fi ;;
    *) echo "fake paseo: $*" >&2; exit 3 ;;
esac
EOF
cat > "$tmp/bin/paseo-agent-usage" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "/run/owner.sock" ] || { echo "fake paseo-agent-usage: адрес $*" >&2; exit 3; }
cat "$FAKE_AGENTS"
EOF
chmod +x "$tmp/bin/paseo" "$tmp/bin/paseo-agent-usage"

limit=500000
bad=0
count=0

# agent <id> <провайдер> <статус> <роль или -> <занято: число|none|empty|string>
#       [окно или -] [ход или -] [archived]
agent() {
    jq -nc --arg id "$1" --arg p "$2" --arg st "$3" --arg role "$4" --arg used "$5" \
        --arg max "${6:--}" --arg turn "${7:-t1}" --arg arch "${8:-}" '{
        id: $id, provider: $p, status: $st,
        labels: (if $role == "-" then {} else {"vps-dev.role": $role} end),
        archivedAt: (if $arch == "" then null else "2026-12-03T10:00:00.000Z" end),
        activeTurnId: (if $turn == "-" then null else $turn end),
        lastUsage: (if $used == "none" then null
                    elif $used == "empty" then {inputTokens: 5}
                    elif $used == "string" then {contextWindowUsedTokens: "600000"}
                    else {contextWindowUsedTokens: ($used | tonumber)}
                         + (if $max == "-" then {contextWindowMaxTokens: 1000000}
                            elif $max == "none" then {} else {contextWindowMaxTokens: ($max | tonumber)} end)
                    end)}'
}

agents() { jq -s . > "$tmp/agents.json"; }

# lenta <id> <типы через пробел>: лента агента после отправки; reminder —
# напоминание наблюдателя, user — чужое сообщение человека
lenta() {
    local id=$1
    shift
    printf '%s\n' "$@" | jq -Rsc '{items: [split("\n")[:-1][]
        | if . == "reminder" then {type: "user_message", text: "context-handoff: твой контекст — 600k токенов (порог 500k). Дойди…"}
          elif . == "user" then {type: "user_message", text: "как дела?"}
          else {type: ., text: "x"} end]}' > "$tmp/logs/$id.json"
}

# run <ожидаемый код> <ожидаемые отправки — id через пробел по алфавиту, или -> [env…]
run() {
    local want_rc=$1 want=$2 rc=0 got
    shift 2
    count=$((count + 1))
    : > "$tmp/sent"
    env -i PATH="$tmp/bin:/usr/bin:/bin" HOME="$tmp/home" FAKE_AGENTS="$tmp/agents.json" \
        FAKE_SENT="$tmp/sent" FAKE_LOGS="$tmp/logs" "$@" "$hook" paseo "$limit" > "$tmp/out" 2>&1 || rc=$?
    got=$(jq -r '.[0]' "$tmp/sent" | sort | paste -sd' ')
    [ -n "$got" ] || got=-
    if [ "$rc" != "$want_rc" ] || [ "$got" != "$want" ]; then
        echo "  ✖ пример $count: ждали код $want_rc и «$want», вышло $rc и «$got»"
        sed 's/^/      /' "$tmp/out"
        bad=1
    fi
    # Каждое сообщение — текст напоминания хука в идущий ход
    if [ -s "$tmp/sent" ] && ! jq -se 'all(.[]; .[1] == "--behavior" and .[2] == "steer"
            and .[3] == "--no-wait" and .[4] == "--prompt" and (.[5]
                | test("^context-handoff: твой контекст — [0-9]+k токенов \\(порог [0-9]+k\\)\\. ")
                  and test("нужен преемник") and test("закоммить")))' "$tmp/sent" >/dev/null; then
        echo "  ✖ пример $count: не тот вид отправки: $(cat "$tmp/sent")"
        bad=1
    fi
}

check() {  # check <описание> <команда…>
    count=$((count + 1))
    "${@:2}" || { echo "  ✖ пример $count: $1"; bad=1; }
}

# ═══ Кому ══════════════════════════════════════════════════════════════════

{
    agent c1 claude running executor 600000      # исполнитель Claude в ходе
    agent x1 codex running executor 700000       # исполнитель Codex в ходе
    agent t1 codex running executor 500000       # ровно порог — уже пора
    agent b1 claude running executor 499999      # чуть ниже — рано
    agent w1 claude running executor 170000 200000   # окно 200 тыс.: порог 160 тыс.
    agent w2 claude running executor 150000 200000
    agent n1 kimi running executor 600000 none -     # окно и ход неизвестны
    agent i1 claude idle executor 900000         # без дела — не будить
    agent m1 claude running - 900000             # мастер: метки нет
    agent r1 claude running reviewer 900000      # ревьюер: метка не та
    agent u1 codex running executor none         # провайдер размер не сообщил
    agent u2 claude running executor empty
    agent u3 claude running executor string
    agent a1 claude running executor 900000 - t1 archived
    agent s1 claude closed executor 900000
    agent e1 codex error executor 900000
    agent '../x' claude running executor 900000  # странный id
} > "$tmp/all.jsonl"
agents < "$tmp/all.jsonl"
run 0 "c1 n1 t1 w1 x1"
check "у окна 200 тыс. порог 160 тыс." \
    jq -e 'select(.[0] == "w1") | .[5] | test("порог 160k")' "$tmp/sent" >/dev/null
check "без дела — без отметки" test ! -e "$state/paseo-i1"
grep -q "c1 (claude, 600k, порог 500k) — напомнил" "$tmp/out" \
    || { echo "  ✖ нет строки о напоминании в выводе: $(cat "$tmp/out")"; bad=1; }

# Тот же ход, ленты ещё нет — ждёт, не дублирует
run 0 -

# Простаивавший исполнитель заработал — пора
sed 's/"id":"i1","provider":"claude","status":"idle"/"id":"i1","provider":"claude","status":"running"/' \
    "$tmp/all.jsonl" > "$tmp/all2.jsonl"
mv "$tmp/all2.jsonl" "$tmp/all.jsonl"
agents < "$tmp/all.jsonl"
run 0 "i1"

# ═══ Доставка ══════════════════════════════════════════════════════════════

# c1 прочитал (после напоминания агент ответил), x1 — steer потерялся: ход
# сменился, а после напоминания агент ничего не сказал
lenta c1 tool_call reminder reasoning tool_call assistant_message
lenta x1 reasoning assistant_message user reminder tool_call
{
    agent c1 claude running executor 650000 - t2
    agent x1 codex running executor 720000 - t2
} | agents
run 0 "x1"
grep -q "c1 (claude) — напоминание дошло" "$tmp/out" \
    || { echo "  ✖ нет строки о доставке: $(cat "$tmp/out")"; bad=1; }
# Дошедшее не повторяется ни в каком ходе; потерянное — третья попытка
{
    agent c1 claude running executor 950000 - t3
    agent x1 codex running executor 730000 - t3
} | agents
run 0 "x1"
# Третья потеря — больше не шлёт, пишет в журнал
{
    agent c1 claude running executor 950000 - t4
    agent x1 codex running executor 740000 - t4
} | agents
run 0 -
grep -q "x1 (codex) — напоминание не дошло за 3 попытки, сдался" "$tmp/out" \
    || { echo "  ✖ нет строки «сдался»: $(cat "$tmp/out")"; bad=1; }
{
    agent c1 claude running executor 950000 - t5
    agent x1 codex running executor 740000 - t5
} | agents
run 0 -

# Ход неизвестен (провайдер его не сообщает): в работе — ждёт; побывал без
# дела и снова в работе — ход сменился, steer потерялся — повтор. Прежняя
# отметка n1 ушла: в списках выше его не было
agent n1 kimi running executor 600000 none - | agents
run 0 "n1"
run 0 -
agent n1 kimi idle executor 600000 none - | agents
run 0 -
agent n1 kimi running executor 600000 none - | agents
run 0 "n1"

# ═══ Отметки ══════════════════════════════════════════════════════════════

# Агента больше нет в списке (архив, удалён) — его отметка уходит; у
# оставшихся — живёт сколько угодно, уборка по возрасту её не трогает
{
    agent k1 claude running executor 600000
    agent k2 codex running executor 600000
} | agents
run 0 "k1 k2"
check "есть отметка k1" test -e "$state/paseo-k1"
touch -d '5 days ago' "$state/paseo-k2"
{
    agent k2 codex running executor 600000
    agent g1 claude running executor 600000
} | agents
run 0 "g1"
check "отметка ушедшего k1 убрана" test ! -e "$state/paseo-k1"
check "старая отметка k2 жива" test -e "$state/paseo-k2"
run 0 -

# ═══ Сбои ══════════════════════════════════════════════════════════════════

# Отправка не прошла — код 1, отметки нет, следующий прогон пробует снова
agent f1 codex running executor 800000 | agents
run 1 "f1" FAKE_SEND_FAIL=1
check "после сбоя отправки отметки нет" test ! -e "$state/paseo-f1"
run 0 "f1"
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
