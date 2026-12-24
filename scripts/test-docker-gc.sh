#!/usr/bin/env bash
# Примеры решений уборки Docker (vps-dev-docker-gc): что она сносит.
# Именованные тома проектов не удаляет никогда —
# ни при исчезнувшей папке, ни в жёстком проходе; давно остановленные
# контейнеры снимает без томов, а работающие и неприкосновенные не трогает; безымянные тома без контейнеров — через сутки.
# Настоящий Docker не вызывается: скрипт ходит в поддельный `docker`,
# который отвечает из файла состояния и записывает, что снесено.
set -euo pipefail

gc="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/ansible/roles/dockergc/files/vps-dev-docker-gc"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

mkdir "$tmp/bin"
cat > "$tmp/bin/docker" <<'EOF'
#!/usr/bin/env python3
# Поддельный docker: состояние — JSON в $FAKE_DOCKER_STATE
# ({"containers": [...], "volumes": [...], "images": [...]}), снесённое пишется в него же.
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
elif a[:1] == ["images"]:
    out = [i["Id"] for i in st.get("images", [])]
elif a[:2] == ["image", "inspect"]:
    print(json.dumps([i for i in st["images"] if i["Id"] in a[2:]]))
elif a[:1] == ["rmi"]:
    st["images"] = [i for i in st["images"] if not set(a[1:]) & {i["Id"], *i["RepoTags"]}]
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
touch -d "$old" "$tmp/docker.pid"   # Docker работает давно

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

# gc <случай> [ключи]: один прогон уборки в своём каталоге учёта.
gc() {
    local name=$1
    shift
    FAKE_DOCKER_STATE="$tmp/$name/state.json" DOCKERGC_LOG_FILE="$tmp/$name/log/dockergc.log" \
        DOCKERGC_PID_FILE="$tmp/docker.pid" DOCKERGC_KEEP_PROJECTS="proj-held proj-lane*" \
        DOCKERGC_VOLUME_GRACE_HOURS=24 PATH="$tmp/bin:$PATH" python3 -I "$gc" "$@" > "$tmp/$name/out" 2>&1 \
        || { echo "  ✖ $name: уборка упала: $(cat "$tmp/$name/out")"; bad=1; }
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

# containers <случай> <ждём через пробел> <что проверяем>
containers() {
    local got
    count=$((count + 1))
    got=$(python3 -I -c 'import json,sys; print(" ".join(sorted(c["Id"] for c in json.load(open(sys.argv[1]))["containers"])))' "$tmp/$1/state.json")
    if [ "$got" != "$2" ]; then
        echo "  ✖ $1: $3 — ждали контейнеров «$2», осталось «$got»"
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

# 2. Папки нет, контейнеров нет — именованные тома проекта остаются.
case_dir gone; mkdir "$tmp/gone/proj-done"
state gone "$(container c2 proj-done "$tmp/gone/proj-done" proj-done_data)" "$(volume proj-done_data proj-done), $(volume proj-done_cache proj-done)"
gc gone
rmdir "$tmp/gone/proj-done"
state gone "" "$(volume proj-done_data proj-done), $(volume proj-done_cache proj-done)"
gc gone; later gone; gc gone; later gone; gc gone
volumes gone "proj-done_cache proj-done_data" "папки нет, контейнеров нет"

# 3. Давно остановленный контейнер исчезнувшей папки снимается, его именованные тома остаются.
case_dir orphan
state orphan "$(container c5 proj-gone "$tmp/orphan/nowhere" proj-gone_data exited)" "$(volume proj-gone_data proj-gone)"
gc orphan
containers orphan "" "контейнер исчезнувшей папки"
volumes orphan "proj-gone_data" "тома контейнера исчезнувшей папки"
later orphan; gc orphan
volumes orphan "proj-gone_data" "тома контейнера исчезнувшей папки и через сутки"

# 4. Одно имя проекта в копии и в основной папке: копию убрали — контейнер
#    копии снят, тома (общие с основной папкой) остаются.
case_dir twins; mkdir "$tmp/twins/main"
state twins "$(container c6 proj-twin "$tmp/twins/main" proj-twin_db), $(container c7 proj-twin "$tmp/twins/copy" proj-twin_db exited)" "$(volume proj-twin_db proj-twin)"
gc twins
containers twins "c6" "контейнер копии снят, основной — нет"
state twins "" "$(volume proj-twin_db proj-twin)"
gc twins; later twins; gc twins
volumes twins "proj-twin_db" "тома проекта после удаления копии"

# 5. Жёсткий проход сторожа диска: именованные тома проекта без папки остаются.
case_dir hard
state hard "$(container c8 proj-hard "$tmp/hard/nowhere" proj-hard_data exited)" "$(volume proj-hard_data proj-hard)"
gc hard --hard; later hard; gc hard --hard
volumes hard "proj-hard_data" "жёсткий проход"

# 6. Тома без контейнера: именованный руками и метка vps-dev.keep остаются,
#    безымянные (с меткой проекта и без) уходят через сутки.
case_dir bare
anon=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
anon2=fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210
state bare "" "$(volume hand-made), $(volume proj-keep_db proj-keep keep), $(volume $anon), $(volume $anon2 proj-work)"
gc bare
volumes bare "$anon $anon2 hand-made proj-keep_db" "безымянные до выдержки ждут"
later bare; gc bare
volumes bare "hand-made proj-keep_db" "безымянные после выдержки снесены"

# 7. Папки проекта нет, а контейнер работает — остаётся и в обычном,
#    и в жёстком проходе.
case_dir alive
state alive "$(container c9 proj-alive "$tmp/alive/nowhere" proj-alive_data)" "$(volume proj-alive_data proj-alive)"
gc alive; gc alive --hard
containers alive "c9" "работающий контейнер исчезнувшей папки"

# 8. Неприкосновенный проект, остановленный давно: контейнеры и образы
#    остаются и без папки, и в жёстком проходе; у соседа — уходят.
case_dir held
image() { # image <id> <проект в метке> <имя образа>
    printf '{"Id": "%s", "Created": "%s", "RepoTags": ["%s:latest"], "Config": {"Labels":
      {"com.docker.compose.project": "%s", "com.docker.compose.service": "app"}}}' "$1" "$old" "$3" "$2"
}
printf '{"containers": [%s, %s, %s], "volumes": [], "images": [%s, %s, %s]}' \
    "$(container h1 proj-held "$tmp/held/nowhere" x exited)" "$(container h2 proj-lane-a "$tmp/held" x exited)" \
    "$(container n1 proj-other "$tmp/held" x exited)" \
    "$(image i1 proj-held proj-held-app)" "$(image i2 proj-other proj-lane-a-app)" \
    "$(image i3 proj-other proj-other-app)" > "$tmp/held/state.json"
gc held; gc held --hard
containers held "h1 h2" "неприкосновенные проекты, остановленные давно"
images=$(python3 -I -c 'import json,sys; print(*[i["Id"] for i in json.load(open(sys.argv[1]))["images"]])' "$tmp/held/state.json")
count=$((count + 1))
[ "$images" = "i1 i2" ] || { echo "  ✖ held: ждали образов «i1 i2», осталось «$images»"; bad=1; }

if [ "$bad" -ne 0 ]; then
    exit 1
fi
echo "  ✔ уборка Docker: примеры сходятся ($count)"
