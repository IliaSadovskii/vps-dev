#!/usr/bin/env bash
# Примеры ответов пробы hook-probe для хука context-handoff: сколько свежих
# журналов пробуется и какое слово в ответе. HOME и журналы субагентов — во
# временном каталоге, живые не читаются; хук — из репозитория.
set -euo pipefail

files="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/style/files"
probe="$files/hook-probe"
real="$files/context-handoff"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bad=0

# Годный журнал — запись assistant с usage. Неудачный — слово "usage" в
# журнале есть (проба его берёт), а записи assistant с usage нет. Пустой —
# субагент ещё не ответил, слова usage нет: такой проба не берёт вовсе.
good='{"type":"assistant","message":{"usage":{"input_tokens":7,"cache_read_input_tokens":0}}}'
fail='{"type":"user","message":{"content":[{"type":"tool_result","usage":{"input_tokens":7}}]}}'
empty='{"type":"user","message":{"content":"Сделай кусок"}}'

# aged <путь> <возраст в минутах> — время правки. Через python, а не
# touch -d: тот понимает «@секунды» только в GNU, а lint гоняют и с BSD.
aged() {
    /usr/bin/python3 -IS -c 'import os, sys, time
at = time.time() - 60 * int(sys.argv[2])
os.utime(sys.argv[1], (at, at))' "$1" "$2"
}

# journal <случай> <возраст в минутах> <содержимое> [сессия] — журнал
# субагента agent-a<возраст>.jsonl; свежесть — временем правки файла.
journal() {
    local dir="$tmp/$1/.claude/projects/-proj/${4:-s1}/subagents"
    mkdir -p "$dir"
    printf '%s\n' "$3" > "$dir/agent-a$2.jsonl"
    aged "$dir/agent-a$2.jsonl" "$2"
}

# unreadable <случай> <возраст в минутах> — журнал, который не открыть.
# Каталогом, а не chmod 000: под root снятые права чтению не мешают.
unreadable() {
    local dir="$tmp/$1/.claude/projects/-proj/s1/subagents"
    mkdir -p "$dir/agent-a$2.jsonl"
    aged "$dir/agent-a$2.jsonl" "$2"
}

# verdict <случай> <ответ> <код> <слово> [середина] [хвост] — одна строка
# «слово: …», с серединой внутри и хвостом в конце.
verdict() {
    if [ "$3" != 0 ] || [[ "$2" != "$4: "* ]] || [[ "$2" != *"${5:-}"* ]] || [[ "$2" != *"${6:-}" ]] \
        || [[ "$2" == *$'\n'* ]]; then
        echo "  ✖ $1: ждали «$4: …${5:-}…${6:-}», вышло (код $3): $2"
        bad=1
    fi
}

# check_with <хук> <случай> <слово> [середина] [хвост] — проба как её зовёт
# роль, на HOME случая.
check_with() {
    local got rc=0
    got="$("$probe" context-handoff "$1" "$tmp/$2" 2>&1)" || rc=$?
    verdict "$2" "$got" "$rc" "${@:3}"
}

# check <случай> <слово> [середина] [хвост] — с хуком из репозитория.
check() { check_with "$real" "$@"; }

# check_short <хук> <случай> <слово> [середина] [хвост] — та же проба, но
# хука ждёт 1 с, а не 30. Предел подменяется в загруженном коде пробы: ни
# ключа, ни переменной окружения для этого у пробы нет, выкатке подменить нечем.
check_short() {
    local got rc=0
    got="$(/usr/bin/python3 -IS -c 'import sys
probe = {"__name__": "probe"}
exec(compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec"), probe)
probe["TIMEOUT"] = 1
print(probe["main"]("context-handoff", sys.argv[2], sys.argv[3]))' "$probe" "$1" "$tmp/$2" 2>&1)" || rc=$?
    verdict "$2" "$got" "$rc" "${@:3}"
}

# stuck_on <файл> <образец agent_id> — хук, который на этих субагентах
# виснет, а на остальных отвечает как настоящий.
stuck_on() {
    cat > "$1" <<EOF
#!/bin/sh
in="\$(cat)"
case "\$in" in *'"agent_id": "'$2'"'*) exec sleep 20 ;; esac
printf '%s' "\$in" | "$real" "\$@"
EOF
    chmod +x "$1"
}

sub() { echo "$tmp/$1/.claude/projects/-proj/${3:-s1}/subagents/agent-a$2.jsonl"; }

# Свежайший годный — без приписки
journal first 1 "$good"
journal first 2 "$fail"
check first ok "" "ok: $(sub first 1)"

# Свежайший неудачный, второй годный — хук жив, в ответе — сколько не сработало
journal second 1 "$fail"
journal second 2 "$good"
check second ok "ok: $(sub second 2) — " "не сработал: 1"

# Годный только третий — ещё пробуем
journal third 1 "$fail"
journal third 2 "$fail"
journal third 3 "$good"
check third ok "ok: $(sub third 3) — " "не сработал: 2"

# Все три неудачные — сигнал, в ответе все три
journal three 1 "$fail"
journal three 2 "$fail"
journal three 3 "$fail"
check three silent "(проверено: 3)" ": $(sub three 1), $(sub three 2), $(sub three 3)"

# Годный только четвёртый по свежести — берём три, сигнал
journal fourth 1 "$fail"
journal fourth 2 "$fail"
journal fourth 3 "$fail"
journal fourth 4 "$good"
check fourth silent "(проверено: 3)" "$(sub fourth 3)"

# Неудачный один, других нет — сигнал
journal single 1 "$fail"
check single silent "(проверено: 1)" ": $(sub single 1)"

# Журналы без слова usage в счёт трёх не идут
journal unanswered 1 "$empty"
journal unanswered 2 "$empty"
journal unanswered 3 "$empty"
journal unanswered 4 "$fail"
journal unanswered 5 "$good"
check unanswered ok "ok: $(sub unanswered 5) — " "не сработал: 1"

# Свежесть — по времени правки, а не по сессии или имени
journal sessions 5 "$fail" s1
journal sessions 1 "$fail" s2
journal sessions 3 "$fail" s3
journal sessions 2 "$good" s1
check sessions ok "ok: $(sub sessions 2 s1) — " "не сработал: 1"

# Ни в одном журнале за неделю нет usage — сигнал, как и раньше
journal nousage 1 "$empty"
check nousage silent "нет записей usage"

# Журналов нет — проверить нечем
mkdir -p "$tmp/none/.claude/projects"
check none skip

# Журнал старше недели, сессия свежая — субагентов за неделю не было,
# проверить нечем
journal old $(( 8 * 24 * 60 )) "$good"
printf '%s\n' "$good" > "$tmp/old/.claude/projects/-proj/s1.jsonl"
check old skip "" "за неделю не было субагентов"

# Сессии за неделю есть, а у субагентов нет ни meta, ни журналов — тоже
# проверить нечем
mkdir -p "$tmp/nosub/.claude/projects/-proj/s1/subagents"
printf '%s\n' "$good" > "$tmp/nosub/.claude/projects/-proj/s1.jsonl"
check nosub skip "" "за неделю не было субагентов"

# Meta субагента за неделю есть, а журналов рядом нет — раскладка поменялась
mkdir -p "$tmp/moved/.claude/projects/-proj/s1/subagents"
printf '{"spawnDepth":1}\n' > "$tmp/moved/.claude/projects/-proj/s1/subagents/agent-a1.meta.json"
aged "$tmp/moved/.claude/projects/-proj/s1/subagents/agent-a1.meta.json" 1
check moved moved "agent-<id>.meta.json" "журналов agent-<id>.jsonl рядом нет"

# Журнал не открыть: один такой — проверить нечем; рядом без usage — тоже;
# рядом годный — хук жив; рядом неудачный — сигнал
unreadable unread 1
check unread skip "" "не прочитано: 1"
unreadable unread-empty 1
journal unread-empty 2 "$empty"
check unread-empty skip "" "не прочитано: 1"
unreadable unread-good 1
journal unread-good 2 "$good"
check unread-good ok "" "ok: $(sub unread-good 2)"
unreadable unread-fail 1
journal unread-fail 2 "$fail"
check unread-fail silent "(проверено: 1)" ": $(sub unread-fail 2)"

# Хука нет — проверить нечем
check_with "$tmp/no-such-hook" second skip "" "хук ещё не установлен"

# Хук, который молчит всегда, — сигнал и на годных журналах
printf '#!/bin/sh\ncat >/dev/null\n' > "$tmp/mute"
chmod +x "$tmp/mute"
check_with "$tmp/mute" second silent "(проверено: 2)" ": $(sub second 1), $(sub second 2)"

# Хук не ответил вовремя — не ответ. Свежайший молчит, второй завис, третий
# молчит — сигнал: зависший его не отменяет
stuck_on "$tmp/stuck2" a2
check_short "$tmp/stuck2" three silent "(проверено: 3, из них не ответил за 1 с: 1)" "$(sub three 3)"

# Свежайший завис, остальные молчат — сигнал
stuck_on "$tmp/stuck1" a1
check_short "$tmp/stuck1" three silent "(проверено: 3, из них не ответил за 1 с: 1)" "$(sub three 3)"

# Свежайший завис, второй годный — хук жив, зависший — в приписке
check_short "$tmp/stuck1" second ok "ok: $(sub second 2) — " "не сработал: 1, из них не ответил за 1 с: 1"

# Завис на всех трёх — определённого ответа нет, проверить нечем
stuck_on "$tmp/stuck" 'a[0-9]*'
check_short "$tmp/stuck" three skip "" "хук не ответил за 1 с"

# Короткий предел сам по себе ответов не меняет
check_short "$real" second ok "ok: $(sub second 2) — " "не сработал: 1"

[ "$bad" -eq 0 ] || exit 1
echo "  ✔ проба хуков: примеры сходятся"
