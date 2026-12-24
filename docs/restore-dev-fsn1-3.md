# Восстановление dev-fsn1-3: чего нет в общей инструкции

Общий порядок — [README, «Новая машина»](../README.md#новая-машина). Здесь то, что есть
только у этой машины; номера шагов — оттуда. На новой машине целиком не проверялось,
подробности — в конце.

## Шаг 1. Реестр

В блоке `dev-fsn1-3` файла `servers.yml`:

| Строка | Что сделать |
|---|---|
| `dev_public_address`, `dev_hardware` | вписать новые |
| `dev_host_fingerprint` | удалить: это ключ старой машины, новый впишешь после первого `apply` |
| `dev_preserve_migrated_runtime` | удалить: с ним `apply` остановится на первой же проверке |
| `dev_migrated_services` со всем вложенным | удалить: без него все службы ставятся как обычно |
| `dev_migrated_volume` со всем вложенным | удалить: это второй диск старой машины |
| `bookmarks_state_dir` и все `backup_*` | оставить |

После этого `make check`, режим `check` у кнопки и проверка кода в PR падают на
`test_inventory_opts_in_only_migrated_host`: тест ждёт перенесённую машину. Это не поломка.
`apply` этот тест не запускает — начинай с него, минуя `check`. Когда машина заработает,
поручи агенту убрать тест вместе с `ansible/preflight-migrated-runtime.yml`.

## Шаг 5. Закладки

Они лежат в своём каталоге: в команде `restore` замени `bookmarks` на `bookmarks-dev-fsn1-3`.

## Шаг 6. Домашний каталог

В `~/.bashrc` и `~/.profile` из копии есть блок с `MAKEFILES` и
`/usr/local/lib/listate-contour-storage/backup.mk`. Он проверяет второй диск старой
машины по серийному номеру, и на новой бэкап контура с ним откажет. Удали блок из обоих
файлов (от `case " ${MAKEFILES-} "` до `esac`), выйди и войди снова. Каталог
`/usr/local/lib/listate-contour-storage` на новую машину не возвращай; его инструкция
`RECOVERY.ru.md` нужна, только если вернулся тот самый диск.

## Шаг 9. Системное

Из `/etc` копии нужны:

```bash
sudo cp -a /var/tmp/etc-back/etc/vps-dev/listate-crm-storage.compose.yaml /etc/vps-dev/
sudo cp -a /var/tmp/etc-back/etc/systemd/system/polymarket-recovery.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
```

Таймер `polymarket-recovery` пока не включай: разрешения бота привязаны к номерам файлов
на старом диске. Порядок — `/projects/polymarket-bot/RECOVERY.md`.

Не возвращай `docker-volume-guard.*`, `paseo-boot-*`, `paseo-tmp-boot.conf`,
`docker.service.d/94-*`, `paseo.service.d/50-*`, `vps-dev-paseo-volume-guard.service` и
строки `/etc/fstab`: они сторожат второй диск старой машины и не дадут Docker и Paseo
запуститься.

В crontab из копии убери `MAKEFILES=…backup.mk` в строке бэкапа контура.

Стенд `listate-crm` ждёт готовые тома — создай их до первого запуска:

```bash
for v in postgres garage-data garage-meta; do docker volume create "listate_$v-hetzner"; done
```

## Шаг 12. Контур Listate

Базы и файлы контура в общую копию **не входят**. У него свой бэкап, свой bucket
в Cloudflare R2 и свой ключ:

- **Адрес bucket и ключи** — `/projects/listate-platform/contour/.local/backup.env`. Файл
  возвращается шагом 8. Bucket — последняя часть `RESTIC_REPOSITORY`.
- **Пароль restic** — там же; запасная копия в Bitwarden, «Listate restic, контур».
- **Как устроен** — `scripts/contour/backup.sh` и `docs/rules/contour.md` в
  `listate-platform`. По правилам проекта восстанавливает только владелец.
- **Снимки** — отдельные: `crm-postgres`, `platform-postgres`, `crm-s3`.

Сначала убери ключи в сторону. `make contour-up` делает бэкап сам, и последним
в bucket лёг бы пустой контур. По той же причине закомментируй строку
`contour-backup` в crontab.

```bash
cd /projects/listate-platform
mv contour/.local/backup.env contour/.local/backup.env.off
docker run --rm --env-file contour/.local/backup.env.off restic/restic:0.19.1 snapshots
mkdir -p /var/tmp/contour-back
for name in crm-postgres platform-postgres crm-s3; do
  docker run --rm --env-file contour/.local/backup.env.off -v /var/tmp/contour-back:/out \
    restic/restic:0.19.1 restore latest --host listate-contour --path "/backup/$name" --target /out
done
sudo chown -R dev: /var/tmp/contour-back
ls /var/tmp/contour-back/backup/*          # globals.sql и *.dump; в crm-s3 — файлы
```

Подними контур, останови всё, что пишет в базы, и залей роли и дампы. «already
exists» у ролей — не ошибка.

```bash
make contour-up
docker ps --format '{{.Names}}' | grep '^listate-contour' | grep -v postgres | xargs docker stop
for pair in crm-postgres:listate-contour-crm-postgres-1 platform-postgres:listate-contour-postgres-1; do
  from=/var/tmp/contour-back/backup/${pair%%:*} box=${pair#*:}
  user=$(docker exec "$box" printenv POSTGRES_USER)
  docker exec -i "$box" psql -U "$user" -d postgres < "$from/globals.sql"
  for dump in "$from"/*.dump; do
    [ "$(basename "$dump")" = postgres.dump ] && continue
    docker exec -i "$box" pg_restore -U "$user" -d postgres --clean --if-exists --create < "$dump"
  done
done
make contour-up
```

Файлы CRM верни в bucket контура (`crm-s3`), когда он запущен:

```bash
value() { sed -n "s/^$1=//p" contour/.local/site.env; }
docker run --rm --network "$(docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}}{{end}}' listate-contour-crm-s3-1)" \
  -v /var/tmp/contour-back/backup/crm-s3:/files:ro \
  -e RCLONE_CONFIG_S3_TYPE=s3 -e RCLONE_CONFIG_S3_PROVIDER=Other \
  -e RCLONE_CONFIG_S3_ENDPOINT=http://crm-s3:3900 -e RCLONE_CONFIG_S3_REGION=garage \
  -e RCLONE_CONFIG_S3_ACCESS_KEY_ID="$(value AWS_ACCESS_KEY_ID)" \
  -e RCLONE_CONFIG_S3_SECRET_ACCESS_KEY="$(value AWS_SECRET_ACCESS_KEY)" \
  rclone/rclone:1.75 copy /files "s3:$(value AWS_BUCKET)"
```

Проверь агентства и фото. Всё на месте — верни бэкап: `mv contour/.local/backup.env.off
contour/.local/backup.env`, раскомментируй строку в crontab, запусти `make contour-backup`.

## Что не проверено

Без новой машины и ключей контура не проверено: `apply` на чистом сервере с
отредактированным реестром (проверены только разбор файла и список задач), копию контура
в R2, `make contour-up` на пустых томах и заливку в него дампов и файлов, запуск бота
после переноса. Проверены на пробных данных только команды restic.
