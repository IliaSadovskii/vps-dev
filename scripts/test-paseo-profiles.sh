#!/usr/bin/env bash
# Профили Paseo роли style: у существующего профиля выкатка обновляет
# systemPrompt и сохраняет ручные модель, размышление, режим и провайдера.
# Берём из роли её же задачи о профилях; paseo подменён и пишет во временный
# config.json.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ansible_run sh -c 'cat > /tmp/t.sh && sh /tmp/t.sh' <<'EOF'
set -eu
fail() { echo "  ✖ $*"; tail -30 /tmp/run.log; exit 1; }
mkdir -p /tmp/bin /tmp/paseo
cat > /tmp/bin/paseo <<'PY'
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
if args[:2] == ["provider", "ls"]:
    print(json.dumps([{"provider": "claude", "label": "Claude", "status": "available"}]))
elif args[:4] == ["daemon", "config", "set", "--home"]:
    path = args[4] + "/config.json"
    config = json.load(open(path))
    section, key = args[5].split(".")
    config.setdefault(section, {})[key] = json.loads(args[6])
    json.dump(config, open(path, "w"))
else:
    sys.exit(f"fake paseo: {args}")
PY
chmod +x /tmp/bin/paseo
python3 - <<'PY'
import json, yaml
json.dump({"daemon": {"agentProfiles": [{
    "id": "vps-dev-reviewer", "name": "старое", "provider": "claude", "model": "m-1", "modeId": "auto",
    "thinkingOptionId": "high", "systemPrompt": "старый", "notes": "старые"}]}}, open("/tmp/paseo/config.json", "w"))
tasks = yaml.safe_load(open("/work/roles/style/tasks/main.yml"))
names = [task["name"] for task in tasks]
part = tasks[names.index("Есть ли config.json Paseo"):
             names.index("Свои провайдеры, профили и корень копий в config.json Paseo") + 1]
yaml.safe_dump([{"hosts": "localhost", "gather_facts": False,
                 "vars_files": ["/work/roles/style/defaults/main.yml"], "tasks": part}],
               open("/tmp/p.yml", "w"), allow_unicode=True)
PY
ln -s /work/roles/style/templates /tmp/templates
PATH=/tmp/bin:$PATH ANSIBLE_LOCAL_TEMP=/tmp/.al ANSIBLE_REMOTE_TMP=/tmp/.ar ansible-playbook -i localhost, -c local \
    -e ansible_become=false -e base_deploy_user="$(id -un)" -e paseo_home=/tmp/paseo /tmp/p.yml > /tmp/run.log 2>&1 \
    || fail "задачи роли упали"
python3 - <<'PY' || fail "профиль не тот"
import json, sys
profiles = {p["id"]: p for p in json.load(open("/tmp/paseo/config.json"))["daemon"]["agentProfiles"]}
got = profiles["vps-dev-reviewer"]
kept = {k: got.get(k) for k in ("provider", "model", "modeId", "thinkingOptionId")}
want = {"provider": "claude", "model": "m-1", "modeId": "auto", "thinkingOptionId": "high"}
if kept != want or "/work/reviewer.md" not in got["systemPrompt"]:
    sys.exit(f"  ✖ вышло {got}")
PY
echo "  ✔ ручные модель, размышление, режим и провайдер целы, systemPrompt обновлён"
EOF
