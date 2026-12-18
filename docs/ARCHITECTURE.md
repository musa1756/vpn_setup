# Архитектура VPN

Документ описывает эталонную конфигурацию двуххопового VPN-комплекса с hardening'ом (IP-адреса `203.0.113.10`, `198.51.100.20` и домены `*.example.com` — примеры).

## 1. Зачем нужна двуххоповая схема (RU Bridge → NL Exit)

1. **Устойчивость на мобильных и жёстких сетях в РФ.** Российские провайдеры и ТСПУ часто режут или троттлят прямой трафик до зарубежных дата-центров (включая подсети популярных облаков), а также фильтруют зарубежные SNI. Трафик до российского VPS (`203.0.113.10`) идёт внутри РФ с минимальной задержкой и не попадает под внешние блокировки.
2. **Запасной прямой маршрут.** Зарубежный узел (`198.51.100.20`) также принимает подключения напрямую (4 протокола). Если российский мост недоступен или обслуживается, клиенты могут переключиться на профили `AMS3-*`.
3. **Разделение ролей.** Мост не выходит в открытый интернет от лица клиентов — его единственная задача принять трафик и пробросить его в зашифрованном туннеле до выходного узла. Внешний IP для всех сайтов — зарубежный (`198.51.100.20`).

## 2. Матрица портов и протоколов

### Узел 1: `vpn-msk` (`203.0.113.10`, `msk.example.com`)

| Порт | Сервис | Tag / Протокол | Транспорт и защита | SNI / Маскировка | Назначение |
|---|---|---|---|---|---|
| `22/tcp` | `sshd` | OpenSSH 9.6 | `AuthenticationMethods publickey`, allowlist jump-хостов + `ufw limit` | — | Администрирование (при необходимости через jump-хост) |
| `443/tcp` | `xray` | `msk-vision` / VLESS | TCP + XTLS-Vision + Reality | `ya.ru:443` | Основной высокоскоростной TCP-профиль |
| `8443/tcp` | `xray` | `msk-xhttp` / VLESS | XHTTP + Reality | `max.ru:443` | Профиль для сетей с агрессивным DPI |
| `2053/tcp` | `xray` | `msk-tls` / VLESS | XHTTP + TLS 1.2+ (ALPN `h2`, `rejectUnknownSni`) | `msk.example.com` (LE) | Запасной TLS-профиль под собственный домен |
| `25443/udp` | `hysteria` | Hysteria2 | QUIC + Salamander obfs + `masquerade` (404 HTML) | `msk.example.com` (LE) | Быстрый UDP-профиль (300/300 Мбит/с) для мобильных сетей |
| `127.0.0.1:10808` | `xray` | `local-hy2-socks` / SOCKS5 | Локальный loopback (TCP+UDP, `auth: password`) | — | Внутренний приёмник трафика от `hysteria` в `xray` |

> [!NOTE]
> У некоторых облачных провайдеров на VPS может быть установлен штатный агент мониторинга (например, `zabbix_agentd` на `10050/tcp`). Снаружи порт закрыт `ufw` (default deny), а изнутри для `xray` и `hysteria` заблокирован через `nftables`.

**Исходящий канал (upstream) с моста на выходной узел:**
- Все inbounds Xray на мосту (`msk-vision`, `msk-xhttp`, `msk-tls`, `local-hy2-socks`) отправляют трафик в outbound `ams3-upstream`.
- Протокол канала: **VLESS + XHTTP + TLS (ALPN `h2`, fingerprint `ios`)** на `198.51.100.20:2053` с SNI `exit.example.com` и выделенным сервисным UUID `msk-bridge` (независим от клиентских ключей).
- DNS для Xray на мосту: `77.88.8.8`, `1.1.1.1`, стратегия `UseIPv4` (изолированный `/etc/vpn-resolv.conf` через `BindReadOnlyPaths`).

### Узел 2: `vpn-ams3` (`198.51.100.20`, `exit.example.com`)

| Порт | Сервис | Tag / Протокол | Транспорт и защита | SNI / Маскировка | Назначение |
|---|---|---|---|---|---|
| `22/tcp` | `sshd` | OpenSSH 9.6 | `AuthenticationMethods publickey`, allowlist jump-хостов + `ufw limit` | — | Администрирование |
| `80/tcp` | `certbot` (on demand) | HTTP-01 ACME | Закрыт постоянно; открывается pre/post-хуками | — | Продление сертификата Let's Encrypt |
| `443/tcp` | `xray` | `vless-xhttp` / VLESS | XHTTP + Reality | `www.surf.nl:443` | Прямой XHTTP Reality профиль |
| `8443/tcp` | `xray` | `vless-vision` / VLESS | TCP + XTLS-Vision + Reality | `www.surf.nl:443` | Прямой Vision Reality профиль |
| `2053/tcp` | `xray` | `vless-xhttp-tls` / VLESS | XHTTP + TLS 1.2+ (ALPN `h2`, `http/1.1`, `rejectUnknownSni`) | `exit.example.com` (LE) | Приём upstream от моста (`msk-bridge`) + прямой TLS-профиль |
| `25443/udp` | `hysteria` | Hysteria2 | QUIC + Salamander obfs (`userpass`) | `exit.example.com` (LE) + proxy `https://www.surf.nl/` | Прямой Hysteria2-профиль |

**Исходящий канал (exit) в интернет:**
- Xray: outbound `direct` (`freedom`, `domainStrategy: UseIPv4`), DNS `1.1.1.1` и `9.9.9.9`.
- Hysteria2: outbound `direct_v4` (`direct`, `mode: 4`).

## 3. Домены и автоматизация TLS (Let's Encrypt)

| Домен | A-запись | Узел | Продление | Способ продления |
|---|---|---|---|---|
| `msk.example.com` | `203.0.113.10` | RU Bridge | авто (90 дней) | `certbot.timer` (`standalone` + ECDSA). Pre-hook временно открывает `80/tcp` в UFW, post-hook закрывает, deploy-hook `vpn-reload.sh` копирует ключи в `/etc/hysteria/tls` и `/usr/local/etc/xray/tls` с правами `640` и перезапускает сервисы. |
| `exit.example.com` | `198.51.100.20` | NL Exit | авто (90 дней) | `certbot.timer` (`standalone` + ECDSA). Pre-hook временно открывает `80/tcp` в UFW, post-hook закрывает, deploy-hook `hysteria-reload.sh` копирует ключи через `install -m 640` и перезапускает `hysteria-server` и `xray`. |

## 4. Трёхуровневая изоляция (Defense in Depth)

Если VPN-серверы находятся в облачном аккаунте или VPC рядом с другими продакшен-проектами, скомпрометированный клиент или баг в прокси не должен давать доступа к приватным сетям, метаданным облака или соседним серверам. Для этого выстроены **три независимых слоя защиты**:

1. **Уровень приложения (Xray routing + Hysteria2 ACL):**
   - Блокировка `bittorrent` (в Xray) и `tcp/25` (защита от SMTP-спама).
   - Полный список bogon/RFC1918/loopback/link-local/CGNAT/облачных метаданных (`169.254.0.0/16`) и IPv6 (`::/0`) — синхронизирован между обоими узлами и обоими сервисами.
   - Явная блокировка собственных публичных IP узлов (`${MSK_PUBLIC_IP}`, `${AMS3_PUBLIC_IP}`) и, при необходимости, IP соседних продакшен-серверов.
   - На обоих TLS-портах `2053/tcp` включён `rejectUnknownSni: true` и `minVersion: "1.2"` — сканеры с чужим или пустым SNI получают TLS alert `112` (`unrecognized name`).
2. **Уровень ядра (`nftables` + `vpn-guard.service`, `/etc/nftables.d/vpn-guard.nft`, права `700`/`600`):**
   - Сервисы `xray` (`uid=997`) и `hysteria` (`uid=995`) запускаются под отдельными системными пользователями.
   - Атомарная загрузка таблицы `inet vpn_guard` (приоритет `-5`) со счётчиками `counter` на всех `drop`-правилах.
   - **На мосту действует строгий default-deny egress allowlist:** `xray` может инициировать новые соединения **только** на `${AMS3_PUBLIC_IP}:2053/tcp` (upstream), `443/tcp` (Reality fallback) и `53/udp,tcp` (DNS), предварительно отрезав все bogon/приватные/локальные адреса и IPv6. `hysteria` может обращаться только к `127.0.0.1:10808` (TCP) и `>=1024` (UDP) + отвечать с `udp sport 25443`.
   - **На выходном узле** `vpn-guard` режет IPv6, `@forbidden_ipv4`, `fib daddr type local`, любой выход не через `eth0` и `tcp/25`.
   - `xray.service` и `hysteria-server.service` имеют `Requires=vpn-guard.service` — без активного `vpn-guard` прокси не стартуют.
3. **Уровень хоста (`ufw` + `systemd` drop-in sandbox + `sysctl` + `journald`):**
   - `ufw` полностью изолирует приватные интерфейсы `eth1` (IPv4 + IPv6) и приватные подсети (`192.168.0.0/16` / `10.110.0.0/16`). Для SSH (`22/tcp`) разрешены доверенные jump-хосты (`jump-host` / `jump-backup`), для остальных включён `ufw limit`.
   - На **обоих** узлах hardening вынесен в drop-in файлы `*.service.d/99-hardening.conf` (переживают обновления `xray`/`hysteria`): `GOMEMLIMIT` (`180MiB`/`128MiB`), `MemoryHigh`/`MemoryMax` (`220M/320M` и `160M/240M`), `NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`, `PrivateDevices`, `ProtectKernelTunables/Modules/ControlGroups`, `RestrictAddressFamilies=AF_INET AF_UNIX`.
   - Единый `sysctl` на обоих узлах: `ip_forward=0`, `accept_redirects=0`, `send_redirects=0`, `accept_source_route=0`, `tcp_syncookies=1`, `fq` + `bbr`, `tcp_fastopen=3`, `tcp_mtu_probing=1`, `rmem_max`/`wmem_max=16MB`, `vm.swappiness=10`.
   - `journald` ограничен `SystemMaxUse=100M` и `MaxRetentionSec=7day` (защита диска и ограничение срока хранения метаданных).
   - Работает `unattended-upgrades` для автоматических патчей безопасности Ubuntu.

## 5. Текущие клиенты

Сейчас в системе вручную прописаны 2 устройства владельца:
- `iphone`
- `mac`

Сгенерированные ссылки лежат на серверах в `/root/vpn-clients/` (права `0700`/`0600`). На Москве и AMS3 используются разные пары UUID, что корректно разделяет доверие между узлами.
