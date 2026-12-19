# Отложено — убрать упоминания Agent of Empires из юнитов

При ближайшей содержательной правке каждого шаблона в `ansible/roles/`
обновить комментарии про aoe. Даже правка комментария перезапускает службу
при выкатке и обрывает сессию, в том числе ту, из которой запущена выкатка.

- `paseo/templates/paseo.service.j2`
- `dinotty/templates/override.conf.j2`
- `codeserver/templates/code-server.service.j2`
