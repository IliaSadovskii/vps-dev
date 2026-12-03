#!/usr/bin/env bash
# Роль session на копии домашнего каталога в контейнере Ansible: каталог
# скиллов, который был ссылкой в рабочую копию, становится папкой; скиллы
# vps-dev в ней — ссылки в источник выкатки; скиллы Paseo и claude.ai
# переезжают копией; прежняя цель не меняется; повторный прогон ничего не
# меняет; свой скилл, которого нет в источнике, уходит, чужая папка цела.
# Скиллов Paseo в прежней цели нет — роль берёт их из пакета Paseo, а нет и
# там — говорит, что делать.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ansible_run sh -c 'cat > /tmp/t.sh && sh /tmp/t.sh || { cat /tmp/run.log 2>/dev/null | tail -30; exit 1; }' <<'EOF'
set -eu
h=/tmp/h; old=/tmp/owner/session/skills; src=$h/.vps-dev/src/session/skills; bundle=/tmp/bundle
export H=$h BUNDLE=$bundle
mkdir -p "$bundle/paseo" "$bundle/paseo-help"; echo bundle > "$bundle/paseo/SKILL.md"; echo bundle > "$bundle/paseo-help/SKILL.md"
fail() { echo "  ✖ $*"; exit 1; }
mkdir -p "$old/docs-base" "$old/paseo" "$old/synced/x" "$old/.trash" "$src/docs-base" "$src/project-connect" \
         "$h/.claude" "$h/.agents"
echo old > "$old/docs-base/SKILL.md"; echo f > "$old/FORMAT.md"
echo p > "$old/paseo/SKILL.md"; echo '{}' > "$old/paseo/.paseo-managed-files.json"; echo s > "$old/synced/x/SKILL.md"
echo new > "$src/docs-base/SKILL.md"; echo pc > "$src/project-connect/SKILL.md"; echo f > "$src/FORMAT.md"
ln -s "$old" "$h/.claude/skills"; ln -s "$old" "$h/.agents/skills"
snapshot() { (cd /tmp/owner && find . | sort && find . -type f | sort | xargs cat) | md5sum; }
before=$(snapshot)

cat > /tmp/p.yml <<'YML'
- hosts: localhost
  gather_facts: false
  vars:
    base_deploy_user: "{{ lookup('env', 'USER_NAME') }}"
    session_home: "{{ lookup('env', 'H') }}"
    session_paseo_bundle: "{{ lookup('env', 'BUNDLE') }}"
  roles: [/work/roles/session]
YML
run() { USER_NAME=$(id -un) ANSIBLE_LOCAL_TEMP=/tmp/.al ANSIBLE_REMOTE_TMP=/tmp/.ar \
        ansible-playbook -i localhost, -c local /tmp/p.yml > /tmp/run.log 2>&1 || { cat /tmp/run.log; fail "роль упала"; }
        sed -n 's/.*changed=\([0-9]*\).*/\1/p' /tmp/run.log | tail -1; }

run > /dev/null
for d in .claude/skills .agents/skills; do
  [ -d "$h/$d" ] && [ ! -L "$h/$d" ] || fail "$d — не папка"
  [ "$(readlink "$h/$d/docs-base")" = "$src/docs-base" ] || fail "$d/docs-base — не ссылка в источник"
  [ "$(readlink "$h/$d/FORMAT.md")" = "$src/FORMAT.md" ] || fail "$d/FORMAT.md — не ссылка в источник"
  [ -L "$h/$d/project-connect" ] || fail "$d/project-connect не поставлен"
  [ -f "$h/$d/paseo/.paseo-managed-files.json" ] && [ ! -L "$h/$d/paseo" ] || fail "$d/paseo не перенесён копией"
  [ "$(cat "$h/$d/paseo/SKILL.md")" = p ] && [ ! -e "$h/$d/paseo-help" ] || fail "$d: при скиллах Paseo в прежней цели взят пакет"
  [ -f "$h/$d/synced/x/SKILL.md" ] && [ -d "$h/$d/.trash" ] || fail "$d: скиллы claude.ai не перенесены"
done
after=$(snapshot)
[ "$before" = "$after" ] || fail "прежняя цель изменилась"
echo "  ✔ ссылка → папка: свои — ссылками, Paseo и claude.ai — копией, прежняя цель цела"

[ "$(run)" = 0 ] || fail "повторный прогон что-то поменял"
echo "  ✔ повторный прогон: changed=0"

rm -rf "$src/project-connect"; mkdir "$h/.claude/skills/mine"; ln -s /tmp/elsewhere "$h/.claude/skills/theirs"
run > /dev/null
[ ! -e "$h/.claude/skills/project-connect" ] && [ ! -L "$h/.claude/skills/project-connect" ] \
  && [ ! -L "$h/.agents/skills/project-connect" ] || fail "убранный из источника скилл остался"
[ -d "$h/.claude/skills/mine" ] && [ -L "$h/.claude/skills/theirs" ] && [ -d "$h/.claude/skills/paseo" ] \
  || fail "чужое тронуто"
echo "  ✔ свой скилл, которого нет в источнике, убран; чужие папка и ссылка целы"

# Прежняя цель без скиллов Paseo (рабочую копию уже подтянули на main).
h=/tmp/h2; old2=/tmp/owner2/session/skills; export H=$h
mkdir -p "$old2/docs-base" "$h/.claude" "$h/.agents" "$h/.vps-dev/src/session"
cp -a "$src" "$h/.vps-dev/src/session/"
ln -s "$old2" "$h/.claude/skills"; ln -s "$old2" "$h/.agents/skills"
run > /dev/null
for d in .claude/skills .agents/skills; do
  [ "$(cat "$h/$d/paseo/SKILL.md")" = bundle ] && [ -f "$h/$d/paseo-help/SKILL.md" ] \
    || fail "$d: скиллы Paseo не поставлены из пакета"
done
[ "$(run)" = 0 ] || fail "повторный прогон после установки из пакета что-то поменял"
echo "  ✔ в прежней цели нет скиллов Paseo — поставлены из пакета Paseo, повтор changed=0"

# Нет ни там, ни в пакете — сообщение в выводе выкатки.
h=/tmp/h3; export H=$h BUNDLE=/tmp/no-bundle
mkdir -p "$h/.claude" "$h/.agents" "$h/.vps-dev/src/session"
cp -a "$src" "$h/.vps-dev/src/session/"
ln -s "$old2" "$h/.claude/skills"; ln -s "$old2" "$h/.agents/skills"
run > /dev/null
grep -q "переустанови скиллы в настройках Paseo" /tmp/run.log || fail "нет сообщения о скиллах Paseo"
[ -d "$h/.claude/skills" ] && [ ! -L "$h/.claude/skills" ] || fail "без скиллов Paseo переход не прошёл"
echo "  ✔ скиллов Paseo нет нигде — переход прошёл, в выводе: переустанови в настройках Paseo"
EOF
