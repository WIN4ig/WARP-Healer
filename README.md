# WARP-Healer

Сторож Cloudflare WARP-туннеля на OpenWrt (AmneziaWG `awg` / WireGuard `wg`): проверяет, что
туннель реально проходит трафик к нужным хостам, и сам перебирает endpoint, порт и параметры
обфускации AWG, когда перестаёт.

- три пакета: `warp-healer` (демон), `luci-app-warp-healer` (интерфейс), `luci-i18n-warp-healer-ru`
  (перевод); все `noarch` — ставятся на любую архитектуру;
- вся оперативная динамика в RAM (`/tmp`), на flash — только конфиг и бэкап AWG-профиля;
- один писатель состояния под общим lock, CLI-действия только кладут флаг в `/tmp`.

Репозиторий: https://github.com/WIN4ig/warp-healer.

## Требования

- OpenWrt 25.12 или новее (пакеты `apk`; для 24.10 и старее нужен `.ipk`-вариант);
- `awg` (amneziawg-tools) или `wg` (wireguard-tools) из соответствующих фидов — в зависимости не
  вынесены, потому что это «одно из двух»;
- `curl`, `jsonfilter`, `ip-full` (нужен `ip rule ... oif`), `openssl-util` — в зависимостях;
- hexdump из busybox (`CONFIG_BUSYBOX_CONFIG_HEXDUMP`) — для генерации масок; без него скрипт
  работает с упрощёнными масками.

## Установка и обновление

Одна команда — и установка, и обновление до последнего релиза (OpenWrt 25.12+, `apk`):

```sh
curl -fsSL https://raw.githubusercontent.com/WIN4ig/warp-healer/main/install.sh | sh
```

Закрепить версию:

```sh
curl -fsSL https://raw.githubusercontent.com/WIN4ig/warp-healer/main/install.sh | sh -s v1.0.0
```

Скрипт [`install.sh`](install.sh) скачивает три пакета релиза из GitHub, ставит их через
`apk add --allow-untrusted`, включает и перезапускает сервис, обновляет ACL LuCI. Конфиг
`/etc/config/warp-healer` при установке и обновлении не перезаписывается.

Вручную то же самое из файлов релиза:

```sh
apk add --allow-untrusted ./warp-healer-1.0.0-r1-all.apk \
                        ./luci-app-warp-healer-1.0.0-r1-all.apk \
                        ./luci-i18n-warp-healer-ru-1.0.0-r1-all.apk
```

Пакеты `noarch` (архитектура видна в метаданных, а не в имени — так устроен формат `apk`):

```sh
apk list -I | grep warp
# warp-healer-1.0.0-r1 noarch {...} [installed]
# luci-app-warp-healer-1.0.0-r1 noarch {...} [installed]
# luci-i18n-warp-healer-ru-1.0.0-r1 noarch {...} [installed]
```

После установки в LuCI появляется **Службы → WARP-Healer**, сервис включён и запущен.
Удаление: `apk del luci-i18n-warp-healer-ru luci-app-warp-healer warp-healer`.

## Быстрый старт

1. Откройте **Службы → WARP-Healer → Интерфейсы**, добавьте интерфейс (например `wan6`),
   задайте проверки — домены или IP, которые должны открываться через туннель. Пример:

   ```
   config interface
   	option iface 'wan6'
   	list checks '1.1.1.1'
   	list checks 'cloudflare.com'
   	option awg_autotune '2'
   ```

2. Сохраните — сервис перезапустится (`ucitrack`).
3. Статус и кнопки — на той же странице: **Test tunnel**, **Switch endpoint**, **Switch node**,
   **Tune AWG params**, **Restore AWG params**, таблица пула с «Use»/«×».

Проверки понимают: IP (ping), `ping:host`, домен или URL (HTTPS), и ИЛИ через ` | `.
Домены резолвятся через DoH `1.1.1.1` (запасной `1.0.0.1`) внутри туннеля, ответ пинится в
`curl --resolve` — системный DNS и провайдер не участвуют.

## Что делает сервис

Каждый проход (по умолчанию раз в 120 с):

- проверяет базовый интернет в обход туннеля (`no_inet`, если пропал);
- прогоняет строгие проверки через туннель: ping с контролем потерь и детектором DPI tail-drop,
  HTTPS с порогами `delay_avg`/`max_http_ms`, при включённом контроле — замер скорости 1 МиБ;
- если всё хорошо — обновляет статус и пул рабочих endpoint'ов;
- если нет — переключает endpoint (сначала из кэша, потом ротация портов на текущем IP, потом
  случайный перебор подсетей CF), проверяет на живом интерфейсе и откатывается при неудаче;
- если туннель не поднимается — двухстадийный автоподбор AWG (`Jc/Jmin/Jmax/I1..I5`, RT) на
  временном интерфейсе `awg_probe`, с откатом на прежний профиль при провале.

Состояния: `ok`, `fallback` (резервный режим — туннель жив, но не все проверки проходят),
`searching`, `autotune`, `no_inet`, `error`.

## Настройки

Форма LuCI: включение, интервал, интерфейсы (проверки, фильтр узлов по IATA, автоподбор AWG) и
блок «Расширенные настройки» (журнал, IP для проверки базового интернета, пороги, минимальная
скорость).

Остальное — в `/etc/config/warp-healer` (форма эти опции не стирает):

| Опция | По умолчанию | Смысл |
|---|---|---|
| `check_logic` | `all` | `all` — все проверки, `any` — хотя бы одна |
| `port_mode` | `primary` | `primary` — 4 порта CF, `all` — 54 |
| `attempts` | `0` | жёсткий лимит попыток за проход (0 — авто) |
| `probe_checks` | — | подмножество проверок для `awg_probe` |
| `awg_polish_obfuscation` | `0` | упрощать `I1`/`I2`/RT в Stage 2 (компромисс против DPI) |
| `check_ip1`, `check_ip2` | — | цели проверок, если список `checks` пуст |

`probe_checks` нужен, когда сайт доступен не со всех выходов WARP: строгая проверка на `awg_probe`
идёт через отдельный аккаунт, и его egress может отличаться от живого туннеля. Тогда нейтральные
цели держат в `probe_checks`, а чувствительные — в `checks`.

## CLI

```
warp-healer --status | --diag | --dry-run
warp-healer --trigger [iface]         # внеочередная проверка
warp-healer --force-switch [iface]    # найти и применить новый endpoint
warp-healer --force-switch-node [iface]
warp-healer --force-autotune [iface]  # подобрать параметры AWG
warp-healer --restore-awg <iface>     # вернуть исходный профиль AWG
warp-healer --use-endpoint <iface> <ip:port>
warp-healer --drop-endpoint <iface> <ip:port>
warp-healer --clear-log
```

`--diag` печатает состояние без секретов (ключи и токены маскируются).

## Диагностика

- `/tmp/warp-healer-status.json` — состояние, endpoint, RTT/потери/скорость (с возрастом замера),
  `persisted` (false — endpoint не записан в UCI), пул и последние пробы;
- `/tmp/warp-healer-log.txt` — журнал (в UI — «Последние события»);
- `warp-healer --diag` — интерфейс, правила маршрутизации, пул, история AWG-профилей, probe-аккаунт;
- в сообщениях статуса видно, какая проверка провалилась: `... (check: ntc.party)`.

## Заметки

- Probe-аккаунт регистрируется анонимно через мобильное API Cloudflare (`CF_REG_*` в скрипте) и
  живёт в RAM: после перезагрузки регистрируется заново. Если API изменится, поиск и автоподбор
  работать не будут — статус `Cannot register WARP probe account`.
- Проверка HTTPS считает успехом любой ответ кроме `000` (включая 403): запрос идёт с `--range 0-0`,
  то есть по заголовкам.
- Ручной автоподбор не меняет endpoint, пока живой туннель проходит проверки, и после изменения
  профиля держит 90-секундную выдержку; при провале — полный откат.
- Пакеты `noarch`, но собраны SDK 25.12 (формат `apk`).

## Лицензия

MIT (см. `LICENSE`). Благодарности: [B1ays/detour](https://github.com/B1ays/detour),
[vernette/warpscout](https://github.com/vernette/warpscout).