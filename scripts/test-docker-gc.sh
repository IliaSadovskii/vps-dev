#!/usr/bin/env bash
# Примеры решений уборки Docker (vps-dev-docker-gc): чьи тома она сносит.
# План paseo-process, Р6: только тома compose-проектов, чьей папки
# (com.docker.compose.project.working_dir) больше нет; проект с папкой
# свои тома держит, даже когда контейнеров нет. Настоящий Docker не
# вызывается: скрипт ходит в поддельный `docker`, который отвечает из
# файла состояния и записывает, что снесено.
set -euo pipefail

gc="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/dockergc/files/vps-dev-docker-gc"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir "$tmp/bin"
cat > "$tmp/bin/docker" <<'EOF'
#!/usr/bin/env python3
# Поддельный docker: состояние — JSON в $FAKE_DOCKER_STATE
# ({"containers": [...], "volumes": [...]}), снесённое пишется в него же.
import json, os, sys
path = os.environ["FAKE_DOCKER_STATE"]
st = json.load(open(path))
a = sys.argv[1:]
out = []
def save():
    json.dump(st, open(path, "w"))
if a[:3] == ["ps", "-a", "-q"]:
    out = [c["Id"] for c in st["containers"]]
elif a[:1] == ["inspect"]:
    print(json.dumps([c for c in st["containers"] if c["Id"] in a[1:]]))
elif a[:2] == ["volume", "ls"]:
    flt = a[a.index("--filter") + 1] if "--filter" in a else ""
    for v in st["volumes"]:
        want = flt.partition("label=")[2]
        k, _, val = want.partition("=")
        if not want or (v.get("Labels") or {}).get(k) == val:
            out.append(v["Name"])
elif a[:2] == ["volume", "inspect"]:
    print(json.dumps([v for v in st["volumes"] if v["Name"] in a[2:]]))
elif a[:2] == ["volume", "rm"]:
    st["volumes"] = [v for v in st["volumes"] if v["Name"] not in a[2:]]
    save()
elif a[:1] == ["rm"]:
    st["containers"] = [c for c in st["containers"] if c["Id"] not in a[1:]]
    save()
print("\n".join(out))
EOF
chmod +x "$tmp/bin/docker"

old="2026-01-01T00:00:00Z"
bad=0
count=0

# container <id> <проект> <папка> <том> [состояние]: JSON контейнера compose.
container() {
    printf '{"Id": "%s", "Name": "/%s-app-1", "Image": "sha256:img", "Created": "%s",
      "State": {"Status": "%s", "FinishedAt": "%s"},
      "Config": {"Labels": {"com.docker.compose.project": "%s",
                            "com.docker.compose.project.working_dir": "%s"}},
      "Mounts": [{"Type": "volume", "Name": "%s"}]}' \
        "$1" "$2" "$old" "${5:-running}" "$old" "$2" "$3" "$4"
}

# volume <имя> [проект] [keep]: JSON тома, создан давно.
volume() {
    local labels='{}'
    [ -n "${2:-}" ] && labels="{\"com.docker.compose.project\": \"$2\"${3:+, \"vps-dev.keep\": \"\"}}"
    printf '{"Name": "%s", "CreatedAt": "%s", "Labels": %s}' "$1" "$old" "$labels"
}

# state <случай> <контейнеры через запятую> <тома через запятую>
state() {
    printf '{"containers": [%s], "volumes": [%s]}' "$2" "$3" > "$tmp/$1/state.json"
}

# gc <случай>: один прогон уборки в своём каталоге учёта.
gc() {
    FAKE_DOCKER_STATE="$tmp/$1/state.json" DOCKERGC_LOG_FILE="$tmp/$1/log/dockergc.log" \
        DOCKERGC_VOLUME_GRACE_HOURS=24 PATH="$tmp/bin:$PATH" python3 -I "$gc" > "$tmp/$1/out" 2>&1 \
        || { echo "  ✖ $1: уборка упала: $(cat "$tmp/$1/out")"; bad=1; }
}

# later <случай>: прошло больше выдержки с первого наблюдения томов.
later() {
    python3 -I - "$tmp/$1/log/volumes-seen.json" <<'EOF'
import json, sys
p = sys.argv[1]
try:
    seen = json.load(open(p))
except OSError:
    sys.exit(0)
json.dump({k: v - 25 * 3600 for k, v in seen.items()}, open(p, "w"))
EOF
}

# volumes <случай> <ждём через пробел> <что проверяем>
volumes() {
    local got
    count=$((count + 1))
    got=$(python3 -I -c 'import json,sys; print(" ".join(sorted(v["Name"] for v in json.load(open(sys.argv[1]))["volumes"])))' "$tmp/$1/state.json")
    if [ "$got" != "$2" ]; then
        echo "  ✖ $1: $3 — ждали томов «$2», осталось «$got»"
        bad=1
    fi
}

case_dir() { mkdir -p "$tmp/$1/log"; }

# 1. Папка проекта есть, контейнеров нет — тома остаются сколько угодно.
case_dir live; mkdir "$tmp/live/proj-work"
state live "$(container c1 proj-work "$tmp/live/proj-work" proj-work_data)" "$(volume proj-work_data proj-work)"
gc live
state live "" "$(volume proj-work_data proj-work)"
gc live; later live; gc live; later live; gc live
volumes live "proj-work_data" "папка есть, контейнеров нет"

# 2. Папки нет, контейнеров нет — тома уходят после прежней выдержки.
case_dir gone; mkdir "$tmp/gone/proj-done"
state gone "$(container c2 proj-done "$tmp/gone/proj-done" proj-done_data)" "$(volume proj-done_data proj-done), $(volume proj-done_cache proj-done)"
gc gone
rmdir "$tmp/gone/proj-done"
state gone "" "$(volume proj-done_data proj-done), $(volume proj-done_cache proj-done)"
gc gone
volumes gone "proj-done_cache proj-done_data" "папки нет — до выдержки тома ждут"
later gone; gc gone
volumes gone "" "папки нет — после выдержки тома снесены"

# 3. Папка проекта неизвестна (контейнеров при уборке не было) — тома остаются.
case_dir unknown
state unknown "" "$(volume proj-old_data proj-old)"
gc unknown; later unknown; gc unknown
volumes unknown "proj-old_data" "папка проекта неизвестна"

# 4. Метка vps-dev.keep держит том и без папки.
case_dir keep; mkdir "$tmp/keep/proj-done"
state keep "$(container c4 proj-done "$tmp/keep/proj-done" proj-done_db)" "$(volume proj-done_db proj-done keep), $(volume proj-done_tmp proj-done)"
gc keep
rmdir "$tmp/keep/proj-done"
state keep "" "$(volume proj-done_db proj-done keep), $(volume proj-done_tmp proj-done)"
gc keep; later keep; gc keep
volumes keep "proj-done_db" "метка vps-dev.keep"

# 5. Контейнер осиротевшего проекта: папки нет — контейнер и тома сразу.
case_dir orphan
state orphan "$(container c5 proj-gone "$tmp/orphan/nowhere" proj-gone_data exited)" "$(volume proj-gone_data proj-gone), $(volume proj-work_data proj-work)"
gc orphan
volumes orphan "proj-work_data" "контейнер проекта без папки"

# 6. Две копии с одним именем проекта: папка одной жива — тома остаются.
case_dir twins; mkdir "$tmp/twins/a" "$tmp/twins/b"
state twins "$(container c6 proj-twin "$tmp/twins/a" proj-twin_data), $(container c7 proj-twin "$tmp/twins/b" proj-twin_data)" "$(volume proj-twin_data proj-twin)"
gc twins
rmdir "$tmp/twins/a"
state twins "" "$(volume proj-twin_data proj-twin)"
gc twins; later twins; gc twins
volumes twins "proj-twin_data" "у проекта жива одна из папок"

# 7. Тома без проекта compose: именованный руками не трогается никогда,
#    безымянный без контейнера уходит после выдержки (как у prune самого Docker).
case_dir bare
anon=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
state bare "" "$(volume hand-made), $(volume $anon)"
gc bare
volumes bare "$anon hand-made" "безымянный том до выдержки ждёт"
later bare; gc bare
volumes bare "hand-made" "безымянный том после выдержки снесён, именованный руками остался"

if [ "$bad" -ne 0 ]; then
    exit 1
fi
echo "  ✔ уборка Docker: примеры сходятся ($count)"
