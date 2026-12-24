#!/usr/bin/env bash
#
# Проверить сам код настройки: сценарии Ansible и скрипты обвязки.

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Реестр разбираем первым: битый YAML здесь роняет выкатку в середине
# прогона, а сообщение приходит от Ansible и указывает не туда. Один раз
# так и вышло — осталась строка-заглушка после добавления машины.
echo "→ Проверяю реестр машин"
ansible_run python3 -c "
import sys, yaml
try:
    d = yaml.safe_load(open('/servers.yml'))
except Exception as e:
    print('  ✖ servers.yml не разбирается:'); print('   ', e); sys.exit(1)
hosts = (d or {}).get('all', {}).get('children', {}).get('dev', {}).get('hosts') or {}
print(f'  ✔ разбирается, машин: {len(hosts)}')
for name, h in hosts.items():
    h = h or {}
    if not h.get('dev_public_address'):
        print(f'  ✖ у машины {name} нет dev_public_address'); sys.exit(1)
    if not h.get('dev_host_fingerprint'):
        print(f'  ⚠ у машины {name} нет отпечатка ключа — впишется после первой выкатки')
"
echo ""
echo "→ Проверяю сценарии Ansible"
ansible_run ansible-lint site.yml

echo ""
echo "→ Проверяю условия первой выкатки перенесённой машины"
docker run --rm --network none \
    --user "$(id -u):$(id -g)" \
    -v "${ROOT_DIR}/ansible:/work:ro" \
    -v "${ROOT_DIR}/servers.yml:/servers.yml:ro" \
    "$ANSIBLE_IMAGE" python3 /work/tests/test-migrated-runtime.py /servers.yml

# Роли кладут на машину не только bash-скрипты: служба лимитов — это скрипт
# на Python. Опечатку в нём иначе поймал бы только systemd на машине, уже
# после выкатки. Разбираем деревом, а не py_compile: тот кладёт рядом
# скомпилированный файл, и в репозитории появлялся бы мусор.
echo ""
echo "→ Проверяю python-скрипты ролей"
py_files=()
while IFS= read -r f; do
    grep -qE '^#!.*python' < <(head -n1 "$f") && py_files+=( "/work/${f#"${ROOT_DIR}/ansible/"}" )
done < <(find "${ROOT_DIR}/ansible" -type f ! -name '*.j2' | sort)

if [ ${#py_files[@]} -eq 0 ]; then
    echo "  скриптов на Python в ролях нет"
else
    ansible_run python3 -c "
import ast, sys
bad = 0
for path in sys.argv[1:]:
    try:
        ast.parse(open(path, encoding='utf-8').read(), filename=path)
    except SyntaxError as e:
        print(f'  \u2716 {path}:{e.lineno}: {e.msg}'); bad = 1
if not bad:
    print(f'  \u2714 разбираются, файлов: {len(sys.argv) - 1}')
sys.exit(bad)
" "${py_files[@]}"
fi

# Разбор дерева не видит строку шебанга: `#!/usr/bin/python3 -I -S` ядро
# передаёт интерпретатору одним аргументом «-I -S», и скрипт на машине не
# стартует вовсе (так и было с хуком context-handoff). Запускать сами
# скрипты ролей здесь нельзя — у них побочные действия. Поэтому запускаем
# пустышку с той же строкой шебанга: пустое тело должно выйти с нулём.
# На хосте, а не в контейнере Ansible: там другой env (busybox) и другие пути.
echo ""
echo "→ Проверяю, что интерпретаторы из шебангов ролей стартуют"
shebang_dir="$(mktemp -d)"
shebang_bad=0
shebang_count=0
while IFS= read -r f; do
    line="$(head -n1 "$f")"
    [[ "$line" == '#!'* ]] || continue
    shebang_count=$((shebang_count + 1))
    printf '%s\n' "$line" > "${shebang_dir}/probe"
    chmod +x "${shebang_dir}/probe"
    if ! err="$("${shebang_dir}/probe" </dev/null 2>&1)"; then
        echo "  ✖ ${f#"${ROOT_DIR}/"}: «${line}» не стартует: ${err%%$'\n'*}"
        shebang_bad=1
    fi
done < <(find "${ROOT_DIR}/ansible" -type f ! -name '*.j2' | sort)
rm -rf "$shebang_dir"
[ "$shebang_bad" -eq 0 ] || exit 1
echo "  ✔ стартуют, файлов: ${shebang_count}"

# Потолок поднимает только владелец. Не влезло — сжимай текст:
# длинные правила занимают контекст в каждой сессии.
# Отрисовывает сам Ansible тем же lookup('template'), что и выкатка, с
# переменными роли style. Общий CLAUDE.md — оба блока, которые пишет
# выкатка, с их маркерами, как их склеивает blockinfile; свой текст
# владельца со страницы :8071 не в счёт. Символы, а не байты: кириллица
# в UTF-8 — два байта на букву.
echo ""
echo "→ Проверяю длину общих правил"
ansible_run sh -c 'cat > /tmp/len.yml && ANSIBLE_REMOTE_TMP=/tmp/.ansible-remote ansible-playbook -i localhost, -c local /tmp/len.yml > /tmp/len.log 2>&1 || { cat /tmp/len.log; exit 1; }; python3 -c "
import json, sys
limits = {\"общий CLAUDE.md\": 3450, \"правила мастера\": 3500, \"ревьюер\": 1500}
got = json.load(open(\"/tmp/len.json\"))
bad = 0
for name, limit in limits.items():
    mark = \"✔\" if got[name] <= limit else \"✖\"
    bad |= mark == \"✖\"
    print(f\"  {mark} {name}: {got[name]} символов из {limit}\")
sys.exit(bad)
"' <<'EOF'
- hosts: localhost
  gather_facts: false
  vars_files: [/work/roles/style/defaults/main.yml]
  vars:
    base_deploy_user: dev
    tpl: /work/roles/style/templates
    work_marker: "{{ style_work_marker }}"
    machine_marker: "{{ style_machine_marker }}"
  tasks:
    - name: Длины
      ansible.builtin.copy:
        dest: /tmp/len.json
        mode: '0600'
        content: >-
          {{ {
            'общий CLAUDE.md': (
              [work_marker | replace('{mark}', 'BEGIN')]
              + lookup('template', tpl ~ '/prompt-work.md.j2').splitlines()
              + [work_marker | replace('{mark}', 'END'), machine_marker | replace('{mark}', 'BEGIN')]
              + lookup('template', tpl ~ '/prompt-machine.md.j2').splitlines()
              + [machine_marker | replace('{mark}', 'END')]) | join('\n') | length + 1,
            'правила мастера': lookup('template', tpl ~ '/work-master.md.j2') | length,
            'ревьюер': lookup('template', tpl ~ '/part-reviewer.md.j2') | length,
          } | to_json }}
EOF

echo ""
echo "→ Проверяю, чьи тома сносит уборка Docker"
"${ROOT_DIR}/scripts/test-docker-gc.sh"

echo ""
echo "→ Проверяю, что сторож диска удаляет в брошенных копиях"
"${ROOT_DIR}/scripts/test-disk-guard.sh"

echo ""
echo "→ Проверяю, как часто heartbeat напоминает о томе с данными"
"${ROOT_DIR}/scripts/test-heartbeat.sh"

echo ""
echo "→ Проверяю ночную копию: восстановление, сбои, роль без ключей"
"${ROOT_DIR}/scripts/test-backup.sh"

echo ""
echo "→ Проверяю, куда ports-web направляет адреса"
"${ROOT_DIR}/scripts/test-ports-web.sh"

echo ""
echo "→ Проверяю, как роль session раскладывает скиллы"
"${ROOT_DIR}/scripts/test-session-skills.sh"

echo ""
echo "→ Проверяю, что сторож ловит ссылки на номера решений в коде"
"${ROOT_DIR}/scripts/test-session-decisions.sh"

echo ""
echo "→ Проверяю ссылки на решения в самом vps-dev"
(
    cd "${ROOT_DIR}"
    session/sample/scripts/check-decisions.sh
    # Местные обозначения: номер с буквой, путь, название через дефис
    # или дата. Слово «план» само по себе бывает и в описаниях подписок.
    numbered='[Рр][ -]?[0-9]+[[:alpha:]]'
    paths='asides[/]|session[/]PLAN\.md([^[:alnum:]_]|$)'
    name='[A-Za-z][A-Za-z0-9]*(-[A-Za-z0-9]+)+'
    date='[0-9]{4}-[0-9]{2}-[0-9]{2}'
    plan="[Пп]лана?[[:blank:]]+($name|$date)"
    DECISIONS_PATTERN="(^|[^[:alnum:]_])($paths|($numbered|$plan)([^[:alnum:]_]|$))" \
        session/sample/scripts/check-decisions.sh
)

echo ""
echo "→ Проверяю, кому хук context-handoff напоминает о передаче"
"${ROOT_DIR}/scripts/test-context-handoff.sh"

echo ""
echo "→ Проверяю, кому из агентов Paseo наблюдатель напоминает о передаче"
"${ROOT_DIR}/scripts/test-context-handoff-paseo.sh"

echo ""
echo "→ Проверяю вход paseo-agent-usage при пароле у демона Paseo"
"${ROOT_DIR}/scripts/test-paseo-agent-usage.sh"

echo ""
echo "→ Проверяю, что выкатка не затирает ручные настройки профилей Paseo"
"${ROOT_DIR}/scripts/test-paseo-profiles.sh"

echo ""
echo "→ Проверяю, кому хук compact-reread напоминает после сжатия"
"${ROOT_DIR}/scripts/test-compact-reread.sh"

# Сам shellcheck ставить на хост нельзя, поэтому запускаем его в контейнере.
#
# Образ не достался — расходимся по-разному, и это важно. На своей машине
# пропуск уместен: причина обычно бытовая (нет сети, предел частоты у Docker
# Hub), а проверка всё равно повторится в CI.
#
# В CI пропускать нельзя. Раньше пропускалось и там: не скачался образ —
# печаталась строка «shellcheck недоступен» и возвращался ноль. Предел
# частоты Docker Hub — дело обыденное, так что правки во всех скриптах
# обвязки могли уехать в main непроверенными, а единственным следом была
# строка в журнале, которую никто не читает. Молчаливо пропущенная проверка
# хуже отсутствующей: на неё рассчитывают.
# Проверяем не только обвязку: роли кладут на машину bash-скрипты (ports,
# ports-web — вместе больше, чем все scripts/*.sh), и они оставались вне
# проверки. Ищем по shebang, а не списком: добавленный скрипт попадёт под
# проверку сам, без правки этого файла. Шаблоны (*.j2) пропускаем — до
# подстановки Jinja это не разбираемый bash.
# Пути собираем от корня репозитория, а не глобом от текущего каталога:
# иначе результат зависит от того, откуда позвали (из корня зовёт make, но
# не обязан звать человек), а незаданный глоб уехал бы в shellcheck строкой.
shell_files=()
while IFS= read -r f; do
    grep -qE '^#!.*(bash|sh)\b' < <(head -n1 "$f") && shell_files+=( "${f#"${ROOT_DIR}/"}" )
done < <(find "${ROOT_DIR}/scripts" "${ROOT_DIR}/ansible" \
             "${ROOT_DIR}/session/skills" "${ROOT_DIR}/session/sample/scripts" \
             \( -path '*/session/skills/paseo*' -o -path '*/session/skills/synced' -o -path '*/session/skills/.trash' \) -prune \
             -o -type f ! -name '*.j2' -print | sort)

if docker image inspect koalaman/shellcheck:stable >/dev/null 2>&1 \
   || docker pull -q koalaman/shellcheck:stable >/dev/null 2>&1; then
    echo ""
    echo "→ Проверяю скрипты обвязки и скрипты ролей"
    docker run --rm -v "${ROOT_DIR}:/mnt" -w /mnt koalaman/shellcheck:stable \
        --external-sources --source-path=/mnt/scripts \
        "${shell_files[@]}" \
        && echo "  без замечаний (проверено файлов: ${#shell_files[@]})"
elif [ -n "${CI:-}" ]; then
    echo ""
    echo "  ✖ shellcheck недоступен: образ koalaman/shellcheck:stable не достался."
    echo "    В CI это отказ, а не пропуск — иначе скрипты уедут непроверенными."
    exit 1
else
    echo "  shellcheck недоступен, пропускаю проверку скриптов"
    echo "  (в CI такой пропуск считается отказом)"
fi
