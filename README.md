# Personal & Scalable VPN Infrastructure

Репозиторий документации, шаблонов конфигурации и операционных скриптов для двуххопового VPN-комплекса на базе **Xray-core** и **Hysteria2**.

Схема рассчитана на личное и семейное использование (iOS / macOS / Android / Windows) с обходом мобильных/ТСПУ-ограничений через российский мост и жёсткой изоляцией VPN-процессов от приватных сетей и соседних серверов. Все IP-адреса и домены в документации и шаблонах (`203.0.113.10`, `198.51.100.20`, `*.example.com`) — учебные плейсхолдеры.

## Обзор узлов

| Роль | Hostname | Провайдер и локация | Публичный IP | Приватный IP | Домен (TLS) | Ресурсы |
|---|---|---|---|---|---|---|
| **RU Bridge** (входной мост) | `vpn-msk` | VPS в РФ (например, Timeweb Cloud, Москва) | `203.0.113.10` | `192.168.0.x` (`eth1`) | `msk.example.com` | 1 vCPU / 1 ГБ RAM (+1 ГБ swap) / 14+ ГБ SSD |
| **NL Exit** (выходной узел) | `vpn-ams3` | Зарубежный VPS (например, DigitalOcean, AMS3) | `198.51.100.20` | `10.110.0.x` (`eth1`) | `exit.example.com` | 1 vCPU / 1 ГБ RAM (+1 ГБ swap) / 24+ ГБ SSD (\$6/мес) |

Оба сервера работают на **Ubuntu 24.04.5 LTS**, **Xray 26.7.28** и **Hysteria2 v2.14.1** без Docker и без тяжёлых веб-панелей.

## Схема трафика

```mermaid
flowchart LR
    Client["Клиент (iPhone / Mac)"]

    subgraph MSK["RU Bridge: vpn-msk (203.0.113.10)"]
        M_V["Xray 443/tcp (Vision Reality, ya.ru)"]
        M_X["Xray 8443/tcp (XHTTP Reality, max.ru)"]
        M_T["Xray 2053/tcp (XHTTP TLS, msk.example.com)"]
        M_H["Hysteria2 25443/udp (Salamander)"]
        M_S["Xray SOCKS5 127.0.0.1:10808"]
        M_H --> M_S
    end

    subgraph AMS["NL Exit: vpn-ams3 (198.51.100.20)"]
        A_T["Xray 2053/tcp (XHTTP TLS, exit.example.com)"]
        A_X["Xray 443/tcp (XHTTP Reality, www.surf.nl)"]
        A_V["Xray 8443/tcp (Vision Reality, www.surf.nl)"]
        A_H["Hysteria2 25443/udp (Salamander)"]
        A_OUT["Freedom direct (IPv4 only)"]
        A_T --> A_OUT
        A_X --> A_OUT
        A_V --> A_OUT
        A_H --> A_OUT
    end

    Internet["Интернет (IPv4)"]

    Client -->|"Основной маршрут (через РФ)"| M_V & M_X & M_T & M_H
    Client -.->|"Прямой маршрут (fallback)"| A_X & A_V & A_T & A_H
    M_V & M_X & M_T & M_S -->|"VLESS + XHTTP + TLS (h2)"| A_T
    A_OUT --> Internet
```

## Структура репозитория

- [docs/SETUP_GUIDE.md](docs/SETUP_GUIDE.md) — **пошаговая инструкция**, как поднять такой же двуххоповый VPN с нуля на своих серверах.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — подробная архитектура, порты, протоколы, TLS/Certbot и 3 уровня изоляции.
- [docs/AUDIT_AND_REFACTORING.md](docs/AUDIT_AND_REFACTORING.md) — чек-лист безопасности, hardening'а и проверки изоляции (P0/P1/P2).
- [docs/SCALING_ROADMAP.md](docs/SCALING_ROADMAP.md) — пошаговый план масштабирования: семья (подписка + CLI) → коммерческий сервис (Remnawave + Telegram-бот + биллинг).
- [docs/OPERATIONS.md](docs/OPERATIONS.md) — эксплуатация: SSH-доступ, проверка статуса, логи, сертификаты, обновления, бэкапы.
- [configs/common/](configs/common/) — общие шаблоны `sysctl`, `sshd` и `journald` (идентичны на обоих узлах).
- [configs/msk-bridge/](configs/msk-bridge/) — очищенные от секретов шаблоны конфигов московского моста (включая `nginx.example.conf` для SNI-мультиплексора и раздачи подписок Family VPN).
- [configs/ams3-exit/](configs/ams3-exit/) — очищенные от секретов шаблоны конфигов амстердамского выходного узла.
- [scripts/healthcheck.sh](scripts/healthcheck.sh) — read-only проверка состояния, сервисов и hardening'а обоих серверов одной командой.
- [scripts/vpn-family](scripts/vpn-family) — CLI для выдачи, просмотра и отзыва личных ссылок-подписок «Family VPN» (`add` / `list` / `show` / `sync` / `revoke`).

## Правило работы с секретами

> [!CAUTION]
> В git-репозитории **запрещено** хранить реальные UUID, Reality `privateKey`, пароли Hysteria2 / Salamander, TLS-ключи и файлы `/root/vpn-clients/*.txt`. Все шаблоны в `configs/` используют плейсхолдеры `${...}`. Локальные бэкапы и файлы секретов игнорируются через `.gitignore`.

## Быстрая проверка состояния

```bash
./scripts/healthcheck.sh
```
