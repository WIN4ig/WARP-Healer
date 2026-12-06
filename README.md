# WARP-Healer

[![Build & Test](https://github.com/WIN4ig/WARP-Healer/actions/workflows/build.yml/badge.svg)](https://github.com/WIN4ig/WARP-Healer/actions/workflows/build.yml)
[![Downloads](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/WIN4ig/WARP-Healer/badges/downloads.json)](https://github.com/WIN4ig/WARP-Healer/releases)
![OpenWrt](https://img.shields.io/badge/OpenWrt-21.02%2B%20(ipk%20%2F%20apk)-00B5E2)
![Arch](https://img.shields.io/badge/Arch-noarch-lightgrey)
![License](https://img.shields.io/badge/License-MIT-green)

Автономный watchdog-демон и LuCI-интерфейс для восстановления **Cloudflare WARP** поверх **AmneziaWG (`awg`)** и **WireGuard (`wg`)** на OpenWrt.

В отличие от простых ping-чекеров, WARP-Healer проверяет реальное прохождение прикладного трафика (HTTP/HTTPS и ping) **внутри самого туннеля**, отличает падение транспорта от недоступности конкретного сайта, предварительно отбирает кандидатов на изолированном probe-интерфейсе `wh_probe` и при необходимости подбирает параметры обфускации AWG без потери рабочего соединения.

<p align="center">
  <img src="docs/luci-overview.png" width="720" alt="Веб-интерфейс WARP-Healer в LuCI">
</p>

---

## Архитектурные принципы

| Принцип | Реализация в коде |
|---|---|
| **Отказоустойчивость прежде всего** | При любом провале подбора или переключения туннель откатывается в последнее доказанно рабочее состояние (`goodstate`); рабочий базовый WARP сохраняется как `fallback`, не прерывая текущие сессии. |
| **Защита flash-памяти (RAM-first)** | Пул endpoint'ов, история проб, DNS-кэш, демпфирование, backoff и cooldown регистрации живут исключительно в `/tmp`. На flash записываются только `/etc/config/warp-healer`, бэкап исходного AWG и подтверждённый рабочий профиль. |
| **Изоляция проверок** | Кандидаты тестируются на собственном временном интерфейсе `wh_probe` с динамически выделяемой свободной таблицей маршрутизации (`55600–55699`). Внутритyннельные домены резолвятся через DoH (`1.1.1.1`, резерв `1.0.0.1`) с привязкой в `curl --resolve`, минуя системный DNS и провайдера. |
| **Конкурентная безопасность** | Один активный проход под атомарным `mkdir`-lock с защитой от PID-reuse, per-section watchdog (`900 с`, эскалация `TERM → KILL` по дереву дочерних процессов) и потокобезопасная очередь удаления из пула. |

---

## Состав пакетов

Все пакеты архитектуры `noarch` (`PKGARCH:=all`) и собираются для OpenWrt **21.02–24.10** (`.ipk` / `opkg`) и **25.12+** (`.apk` / `apk`):

| Пакет | Назначение |
|---|---|
| `warp-healer` | Основной демон `/usr/bin/warp-healer`, `procd`-сервис, `ifup`-hotplug и базовая конфигурация |
| `luci-app-warp-healer` | Веб-интерфейс **Службы → WARP-Healer** с live-статусом, пулом RAM, журналом и управлением |
| `luci-i18n-warp-healer-ru` | Русская локализация LuCI-интерфейса (`.lmo`) |

**Зависимости:** `curl`, `jsonfilter`, `ip-full` (`ip rule ... oif`), а также один из установленных инструментов: `awg` (`amneziawg-tools` **1.0 / 1.5 / 2.0 / 3.0 / 3.1** — возможности флагов определяются автоматически) или `wg` (`wireguard-tools`).  
**Опционально:** `openssl-util` — для генерации динамических QUIC Initial масок `I1` по RFC 9001 (на AWG 1.5+, без него используются статические маски).

---

## Установка и обновление

### Автоматическая установка (рекомендуется)

```sh
curl -fsSL https://raw.githubusercontent.com/WIN4ig/WARP-Healer/main/install.sh | sh
```

Установка конкретной версии:

```sh
curl -fsSL https://raw.githubusercontent.com/WIN4ig/WARP-Healer/main/install.sh | sh -s v1.1.7
```

Установщик автоматически определяет менеджер пакетов (`apk` или `opkg`), в интерактивном режиме спрашивает установку русской локализации (`[y/N]`, по умолчанию без неё; для автоматизации можно задать `WARP_HEALER_RU=1` или `0`), загружает нужные пакеты из GitHub Releases, **строго проверяет контрольные суммы по `SHA256SUMS`** (fail-closed при расхождении или ошибке загрузки сумм), устанавливает пакеты, перезапускает `rpcd` и сбрасывает кэш LuCI. Существующий `/etc/config/warp-healer` при обновлении сохраняется.

> **Примечание для OpenWrt 21.02–24.10:** требуется установленный стек WireGuard или AmneziaWG (`wireguard-tools` / `amneziawg-tools`); быстрые TCP-проверки через `ucode-mod-socket` включаются на OpenWrt 24.10+, а на 21.02–23.05 автоматически используется `curl`.

> **Примечание:** при лимите GitHub API за общим NAT (CGNAT) передайте токен: `GITHUB_TOKEN=<token> sh install.sh`.

### Установка вручную / удаление

```sh
# Установка локальных пакетов (OpenWrt 25.12+, apk)
apk add --allow-untrusted ./warp-healer-*.apk ./luci-app-warp-healer-*.apk ./luci-i18n-warp-healer-ru-*.apk

# Установка локальных пакетов (OpenWrt 21.02–24.10, opkg)
opkg install ./warp-healer_*.ipk ./luci-app-warp-healer_*.ipk ./luci-i18n-warp-healer-ru_*.ipk

# Полное удаление
apk del luci-i18n-warp-healer-ru luci-app-warp-healer warp-healer
# или для opkg:
opkg remove luci-i18n-warp-healer-ru luci-app-warp-healer warp-healer
```

---

## Быстрый старт

1. Откройте **Службы → WARP-Healer → Интерфейсы**.
2. Добавьте ваш WireGuard/AmneziaWG-интерфейс (например, `wan6`) и укажите целевые проверки, которые должны открываться **через WARP**:

```uci
config interface
	option iface 'wan6'
	list checks '1.1.1.1'
	list checks 'ntc.party | cloudflare.com'
	option node_mode 'disabled'
	option awg_autotune '2'
```

3. Нажмите **Сохранить и применить** — сервис автоматически перезапустится.

### Формат проверок (`checks`)

| Запись | Тип проверки |
|---|---|
| `1.1.1.1` или `ping:host` | ICMP ping через туннель (с учётом процента потерь и детектора DPI tail-drop) |
| `example.com` или `https://host/path` или `curl:target` | HTTPS-запрос (`--range 0-0`, успех — любой HTTP-код кроме `000`) через DoH внутри туннеля |
| `tcp:host:port` | Быстрая проверка TCP-рукопожатия (неблокирующий `SO_BINDTODEVICE` через `ucode-mod-socket` при наличии, иначе `curl`; удобно для не-HTTP портов, например DC Telegram `443`) |
| `host1 \| host2` | Группа `ИЛИ` — достаточно успеха хотя бы одной цели внутри строки |

---

## Как работает восстановление

Фоновая служба работает резидентно (`--daemon`, без холодных перезапусков `procd` на каждом интервале) и просыпается каждые `timeout` секунд либо мгновенно по сигналу `SIGUSR1` (при `ifup` внешнего WAN-интерфейса или нажатии кнопки в LuCI через `rpcd`/`ubus`). Каждый проход выполняет строгую лестницу решений:

```text
Базовый интернет (check_inet1/2)
  ├── Нет ──▶ статус: no_inet (туннель не трогаем)
  └── Есть ─▶ Строгие checks на живом интерфейсе
                ├── OK ──▶ обновляем RAM-пул (сортировка по loss, затем RTT) + goodstate
                └── FAIL ─▶ Туннель базово жив? (cdn-cgi/trace)
                              ├── ДА (целевой сбой)
                              │     1. Повтор через 12 с
                              │     2. Восстановление verified state (goodstate)
                              │     3. 1 эксперимент на 3 endpoint'ах раз в 5/10/15/30 мин
                              │     4. При полном отказе проб ─▶ auto_awg_sweep
                              │     5. Иначе ─▶ статус: fallback (живой туннель сохранён)
                              └── НЕТ (транспорт мёртв)
                                    1. Быстрый прогон RAM-пула (до 5 лучших endpoint'ов)
                                    2. Ротация портов на текущем IP (сначала основные 4, при недоступности — доп. порты)
                                    3. Случайные /24 подсети Cloudflare (порог bonus при RTT > 45 мс / loss > 0; при промахе по 4 основным портам — авто-фолбэк на доп. порты)
                                    4. Автоподбор AWG (если 0 handshake или мёртвый транспорт)
                                    5. Backoff: 5 мин ─▶ 10 мин ─▶ 15 мин ─▶ 30 мин
```

### Статусы интерфейса

| Статус | Смысл |
|---|---|
| `ok` | Все пользовательские проверки и фильтры нод пройдены |
| `fallback` | **Резервный WARP**: базовый трафик Cloudflare работает, но строгие проверки или подбор пока не сошлись — рабочий канал сохранён |
| `starting` | Стартовая пауза ожидания handshake после подъёма интерфейса (`iface_up_grace_s`) |
| `searching` | Идёт поиск нового endpoint / ноды |
| `autotune` | Идёт двухстадийный подбор или 90-секундная выдержка профиля AWG |
| `no_inet` | Отсутствует базовый интернет в обход туннеля |
| `error` | Рабочий endpoint не найден либо ошибка инициализации probe-интерфейса |

### Двухстадийный подбор AWG (`AmneziaWG`)

1. **Stage 1 (поиск рабочего профиля):** определяет поддерживаемые возможности установленного `awg` (`1.0 / 1.5 / 2.0 / 3.0 / 3.1`) и перебирает **только совместимые с WARP** клиентские параметры (`Jc`/`Jmin`/`Jmax`, для `1.5+` — динамические генераторы `I1` QUIC/DNS/STUN/SIP и встроенные пресеты, для `3.0+` — `content-padding-addition`). Серверно-зависимые параметры (`S1–S4`, `H1–H4`, `header-protection-key`) и `random-trailers` не включаются (при ручном запуске на уже работающем туннеле endpoint фиксируется).
2. **Stage 2 (оптимизация):** убирает лишний оверхед (`random-trailers`, `I2`, укорачивает `I1`, сжимает широкий `content-padding-addition` / `Pad` до `10-20` или `16-48` без полного отключения, снижает `Jc` и окно `Jmin-Jmax`), принимая шаг только если RTT не вырос более чем на `20 мс`, а скорость — не ниже `70%` от базы.
3. **Soft-apply и 90-секундный soak:** оптимизированный профиль применяется без принудительного rekey, ждёт естественного handshake (`<= 150 с`, с фоновым аварийным таймером отката на случай `kill -9`), затем выдерживается `90 с` и проходит канарейку `2 из 3`. При провале происходит откат на профиль Stage 1 или исходный профиль.

---

## Конфигурация (LuCI и UCI)

Часто используемые настройки вынесены в LuCI, остальные задаются напрямую в `/etc/config/warp-healer` и не затираются формой при сохранении.

### Глобальная секция `config warp-healer 'main'`

| Опция | По умолчанию | В LuCI | Описание |
|---|---|---|---|
| `enabled` | `1` | Да | Включение/выключение службы |
| `timeout` | `120` | Да | Интервал фоновых проверок (сек) |
| `log` | `0` | Да | Дублирование событий в системный журнал (`logread`) |
| `check_inet1` | `8.8.8.8` | Да | Основной IP для проверки базового интернета |
| `check_inet2` | `1.1.1.1` | Да | Запасной IP для проверки базового интернета |
| `check_delay` | `1` *(UCI конфиг)* / `0` *(код)* | Да | Включить проверку порогов RTT, HTTPS/TCP и скорости |
| `delay_avg` | `150` | Да | Максимальный допустимый средний ping RTT (`50–1000` мс) |
| `max_http_ms` | `3000` | Да | Максимальное время HTTPS/TCP-ответа (`0` = выкл., `500–6000` мс) |
| `min_speed_kbps` | `500` | Да | Минимальная скорость загрузки 1 МиБ (`0` = выкл., `0–50000` kbps); в фоне проверяется каждые `15` мин (с обходом при активном трафике и защитой от схлопывания `< 20%` базы и `< 2` Мбит/с) |
| `max_switches_hour` | `4` | Нет (UCI) | Лимит авто-переключений при живом транспорте в час (`0` = без ограничения; при мёртвом канале не блокирует ремонт) |
| `manual_grace_s` | `600` | Нет (UCI) | Пауза защитного удержания после ручного выбора при живом транспорте (сек) |
| `confirm_delay_s` | `15` | Нет (UCI) | Задержка быстрого подтверждения при первом сбое до ухода в длинный backoff (мин. `5` сек) |
| `iface_up_grace_s` | `60` | Нет (UCI) | Стартовая пауза ожидания handshake после подъёма интерфейса (сек, статус `starting`) |

### Секция интерфейса `config interface`

| Опция | По умолчанию | В LuCI | Описание |
|---|---|---|---|
| `iface` | — | Да | Имя интерфейса OpenWrt с протоколом `amneziawg` или `wireguard` |
| `checks` | — | Да | Список проверок (домены, IP, `ping:host`, `\|` для ИЛИ) |
| `node_mode` | `disabled` | Да | Фильтр выходных нод Cloudflare по IATA: `disabled`, `include`, `exclude` |
| `nodes` | — | Да | Список IATA-кодов (например, `HEL`, `ARN`, `FRA`) |
| `awg_autotune` | `2` | Да | Автоподбор AWG: `0` — выкл., `1` / `2` — после N проходов подряд без handshake |

> Все строки в `checks` проверяются по логике **И** (`|` внутри строки — **ИЛИ**). Поиск endpoint'ов использует адаптивный лимит попыток за раунд (`20 → 12 → 8` при повторных сбоях) и автоматический выбор портов: сначала 4 стандартных порта WARP (`2408, 500, 1701, 4500`), а при отсутствии handshake автоматически подключаются дополнительные. Проверка новых версий на GitHub всегда активна.

Пользовательский список подсетей можно задать в `/etc/warp-healer.subnets` (по префиксу `/24` вида `162.159.192` или CIDR `/16`–`/24`).

---

## CLI и диагностика

```sh
warp-healer --version                         # Версия пакета (-v)
warp-healer --status                         # Текущий JSON-статус
warp-healer --diag                           # Сводка по интерфейсам, пулу, логам (секреты маскируются)
warp-healer --dry-run                        # Пробная проверка без изменений в системе
warp-healer --trigger [iface]                # Внеочередная проверка
warp-healer --force-switch [iface]           # Принудительный подбор нового endpoint
warp-healer --force-switch-node [iface]      # Поиск другой выходной ноды Cloudflare (до 3 раундов)
warp-healer --force-autotune [iface]         # Двухстадийный подбор параметров AWG
warp-healer --restore-awg <iface>            # Восстановление исходного профиля AWG из бэкапа
warp-healer --use-endpoint <iface> <ip:port> # Ручное переключение на выбранный endpoint
warp-healer --drop-endpoint <iface> <ip:port># Удаление endpoint из RAM-пула (мгновенно или в очередь)
warp-healer --clear-log                      # Очистка журнала /tmp/warp-healer-log.txt
```

> **Примечание:** в режиме демона (`--daemon`) ожидание работает событийно по `SIGUSR1` — штатные команды (`--trigger`, `--force-*`, `hotplug`, кнопки LuCI) посылают его автоматически. При ручном создании флага через `touch` без сигнала он будет обработан на следующем плановом проходе (через `timeout`) либо сразу после `kill -USR1 <pid>`.

### Файлы диагностики в RAM (`/tmp`)

- `/tmp/warp-healer-status.json` — сводный JSON для LuCI (`state`, `endpoint`, `colo`, `rtt_ms`, `loss_pct`, `speed_kbps`, `speed_age_s`, `persisted`, `switches_24h`, `last_switch_ts`, `last_switch_reason`, `pool`, `probes`).
- `/tmp/warp-healer-log.txt` — кольцевой журнал событий демона (авторотация до 500 строк).
- `/tmp/warp-healer-good.<iface>` — RAM-пул проверенных endpoint'ов (до 8 записей, сортировка по потерям и RTT).

---

## Тестирование и сборка

Проверка синтаксиса, переводных ключей и модульных тестов:

```sh
sh tools/test_functions.sh
python3 tools/build_lmo.py --check
shellcheck -s sh -S error -e SC1091 tools/test_functions.sh install.sh \
  rootfs/etc/init.d/warp-healer rootfs/etc/hotplug.d/iface/60-warp-healer \
  rootfs/usr/libexec/rpcd/warp-healer rootfs/usr/bin/warp-healer
```

Сборка пакетов выполняется автоматически в GitHub Actions (`.github/workflows/build.yml`): `.apk` на базе OpenWrt 25.12 SDK и `.ipk` на базе OpenWrt 21.02 SDK.

---

## Ограничения

- Анонимная регистрация probe-аккаунта выполняется через мобильное API Cloudflare (`api.devices.cloudflare.com`). При временной недоступности API поиск новых endpoint'ов и подбор AWG уходят в экспоненциальный cooldown в RAM (`5 → 15 → 30 мин`).
- Для изолированного тестирования `wh_probe` динамически подбирается свободная таблица маршрутизации из диапазона `55600–55699` (проверяются `rt_tables`, активные правила и маршруты), которая полностью очищается и освобождается при каждом завершении проверки.

## Планы (TODO)

- **Полная поддержка IPv6-эндпоинтов:** сканирование IPv6-подсетей Cloudflare WARP, изоляция probe-маршрутизации, пул и переключение endpoint'ов по IPv6 (сейчас поддерживаются ручные `[IPv6]:port` endpoint'ы через `--use-endpoint`).
- **Живое тестирование на прошивках `opkg` (`21.02–24.10` / GL.iNet 4.x):** сборка `.ipk` на OpenWrt 21.02 SDK, BusyBox/LuCI 21.02+ совместимость и `install.sh` (`opkg`) проверены; остаётся прогон на реальном устройстве с прошивкой 21.02–24.10.

---

## Лицензия

[MIT](LICENSE). Идеи и алгоритмы частично вдохновлены проектами [B1ays/detour](https://github.com/B1ays/detour), [vernette/warpscout](https://github.com/vernette/warpscout) и [dedikar/RR-WARP-Scanner](https://github.com/dedikar/RR-WARP-Scanner).
