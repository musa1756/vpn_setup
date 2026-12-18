# Как поднять свой двуххоповый VPN с нуля

Пошаговая инструкция для тех, кто хочет развернуть точно такую же схему (RU-мост → зарубежный выходной узел) на своих серверах. Все реальные ключи, UUID, пароли и домены вы генерируете самостоятельно — в репозитории лежат только шаблоны с плейсхолдерами `${...}`.

## Что понадобится

1. **Два VPS на Ubuntu 24.04 LTS** (хватит тарифа `1 vCPU / 1 ГБ RAM / 15+ ГБ SSD`):
   - **Мост (Bridge)** — в РФ (например, Timeweb Cloud, Selectel, Cloud.ru).
   - **Выходной узел (Exit)** — за рубежом (например, DigitalOcean AMS3, Hetzner, Vultr).
2. **Два домена или поддомена** с A-записями:
   - `<BRIDGE_DOMAIN>` → IP моста (например, `msk.example.com`);
   - `<EXIT_DOMAIN>` → IP выходного узла (например, `exit.example.com`).
3. **SSH-доступ** под `root` на оба сервера (лучше сразу по SSH-ключу).
4. **Клиент на телефоне/компьютере**: например, **Happ**, **Streisand**, **v2rayN** или **Hiddify**.

## Шаг 1. Подготовка обоих серверов

Выполните на **обоих** серверах:

```bash
apt update && apt upgrade -y
apt install -y curl jq ufw nftables certbot unattended-upgrades qrencode python3

# Swap 1 ГБ (если ещё не создан)
if ! swapon --show | grep -q /swapfile; then
  fallocate -l 1G /swapfile && chmod 600 /swapfile
  mkswap /swapfile && swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# Общие настройки ядра, SSH и логов (скопируйте из configs/common/)
cp sysctl-vpn.conf /etc/sysctl.d/99-vpn.conf
sysctl --system

cp journald-99-vpn-limits.conf /etc/systemd/journald.conf.d/99-vpn-limits.conf
systemctl restart systemd-journald
```

> [!WARNING]
> Перед применением `configs/common/sshd-vpn-hardening.conf` убедитесь, что вход по SSH-ключу уже работает и в нём нет опечаток, иначе можно потерять доступ к серверу. Проверьте `sshd -t`, затем перезагрузите `systemctl reload ssh`.

## Шаг 2. Установка Xray-core и Hysteria2

Выполните на **обоих** серверах:

```bash
# Xray-core (без тяжёлых geodata)
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install --without-geodata

# Hysteria2
bash <(curl -fsSL https://get.hy2.sh/)
```

Создайте отдельные системные каталоги под TLS-сертификаты и права для сервисных пользователей:

```bash
mkdir -p /etc/hysteria/tls /usr/local/etc/xray/tls /etc/nftables.d
chmod 700 /etc/nftables.d
```

## Шаг 3. Выпуск TLS-сертификатов Let's Encrypt

Выполните на **мосте** (замените `<BRIDGE_DOMAIN>` и `<EMAIL>`):

```bash
ufw allow 80/tcp
certbot certonly --standalone --key-type ecdsa -d <BRIDGE_DOMAIN> --agree-tos -m <EMAIL> --non-interactive
ufw delete allow 80/tcp
```

То же самое на **выходном узле** для `<EXIT_DOMAIN>`.

Скопируйте сертификаты в рабочие директории сервисов (на каждом сервере со своим доменом):

```bash
DOMAIN="<BRIDGE_DOMAIN>" # или <EXIT_DOMAIN>
install -m 640 -o root -g hysteria "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" /etc/hysteria/tls/fullchain.pem
install -m 640 -o root -g hysteria "/etc/letsencrypt/live/${DOMAIN}/privkey.pem"  /etc/hysteria/tls/privkey.pem
install -m 640 -o root -g nogroup  "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" /usr/local/etc/xray/tls/fullchain.pem
install -m 640 -o root -g nogroup  "/etc/letsencrypt/live/${DOMAIN}/privkey.pem"  /usr/local/etc/xray/tls/privkey.pem
```

> [!TIP]
> Чтобы сертификаты продлевались автоматически, добавьте pre/post-хуки в `/etc/letsencrypt/renewal-hooks/` (временное открытие/закрытие `80/tcp` в `ufw`) и deploy-хук, который повторяет `install -m 640` и перезапускает `xray` и `hysteria-server`. Подробности — в [docs/OPERATIONS.md](OPERATIONS.md#4-обновление-сертификатов-lets-encrypt).

## Шаг 4. Генерация собственных ключей и секретов

Сгенерируйте все секреты **локально** (не храните их в git):

```bash
# Пары Reality-ключей (по одной на каждый сервер)
xray x25519   # запишите Private key и Public key

# Short ID для Reality (по одному на сервер)
openssl rand -hex 8

# UUID для клиентов и сервисного канала bridge -> exit
uuidgen | tr '[:upper:]' '[:lower:]'

# Пароли для Hysteria2, Salamander и локального SOCKS5
openssl rand -base64 24
```

Сохраните значения в личном менеджере паролей — они понадобятся для заполнения шаблонов и генерации клиентских ссылок.

## Шаг 5. Настройка выходного узла (Exit)

1. Скопируйте шаблоны из `configs/ams3-exit/`:
   - `xray-config.example.json` → `/usr/local/etc/xray/config.json`
   - `hysteria-config.example.yaml` → `/etc/hysteria/config.yaml`
   - `nftables-vpn-guard.nft` → `/etc/nftables.d/vpn-guard.nft`
   - `systemd/vpn-guard.service` → `/etc/systemd/system/vpn-guard.service`
   - `systemd/xray-99-hardening.conf` → `/etc/systemd/system/xray.service.d/99-hardening.conf`
   - `systemd/hysteria-99-hardening.conf` → `/etc/systemd/system/hysteria-server.service.d/99-hardening.conf`
2. Замените все плейсхолдеры `${...}` на свои IP, домены и секреты (имя выходного интерфейса можно проверить через `ip route get 1.1.1.1`).
3. Проверьте конфиги и запустите сервисы:

```bash
nft -c -f /etc/nftables.d/vpn-guard.nft
/usr/local/bin/xray run -test -config /usr/local/etc/xray/config.json

systemctl daemon-reload
systemctl enable --now vpn-guard xray hysteria-server
```

4. Откройте нужные порты в `ufw`:

```bash
ufw default deny incoming
ufw default allow outgoing
ufw limit 22/tcp
ufw allow 443/tcp
ufw allow 8443/tcp
ufw allow 2053/tcp
ufw allow 25443/udp
ufw enable
```

## Шаг 6. Настройка моста (Bridge)

1. Скопируйте шаблоны из `configs/msk-bridge/` по тем же путям, что и на выходном узле.
2. Замените все плейсхолдеры `${...}` на свои значения:
   - в `xray-config.json` укажите IP и домен своего выходного узла (`<EXIT_IP>:2053`, `<EXIT_DOMAIN>`) и сервисный UUID `msk-bridge`, который добавлен на выходе;
   - в `nftables-vpn-guard.nft` укажите IP своего выходного узла в allowlist (иначе мост не сможет достучаться до него!).
3. Проверьте и запустите сервисы:

```bash
nft -c -f /etc/nftables.d/vpn-guard.nft
/usr/local/bin/xray run -test -config /usr/local/etc/xray/config.json

systemctl daemon-reload
systemctl enable --now vpn-guard xray hysteria-server
```

4. Настройте `ufw` (та же схема портов: `22/tcp`, `443/tcp`, `8443/tcp`, `2053/tcp`, `25443/udp`).

> [!NOTE]
> Если на мосту используется `nginx.example.conf` (SNI-мультиплексор на `443/tcp` для одновременной работы Reality и страницы подписок `/s/<токен>`), то Xray Reality слушает локально `127.0.0.1:10443`, а Nginx принимает внешний `443/tcp`. Подробнее — в [docs/OPERATIONS.md](OPERATIONS.md#8-семейные-подписки-vpn-family--nginx).

## Шаг 7. Подключение клиентов и выдача подписок

### Вариант А: одна ссылка-подписка через `vpn-family` (рекомендуется для семьи/друзей)

На мосту установите `scripts/vpn-family` в `/usr/local/sbin/vpn-family` и создайте `/etc/vpn-family.env` по шаблону `configs/msk-bridge/vpn-family.env.example` (заполнив свой домен, IP, Reality public key, short ID и порты). После этого добавляйте пользователей одной командой:

```bash
vpn-family add alice
vpn-family list
vpn-family revoke alice
```

Утилита создаст отдельные UUID/пароль, обновит конфиги Xray и Hysteria2 и выдаст ссылку-подписку и QR-код для приложения Happ (3 профиля: `HY2`, `TLS`, `XHTTP`).

### Вариант Б: ручные ссылки

В клиенте (Happ / Streisand / v2rayN) добавьте VLESS-профили (`<BRIDGE_IP>:443` Vision Reality, `<BRIDGE_IP>:8443` XHTTP Reality, `<BRIDGE_DOMAIN>:2053` XHTTP TLS) и Hysteria2 (`<BRIDGE_DOMAIN>:25443` с `obfs=salamander`).

## Шаг 8. Проверка

1. Проверьте сервисы на обоих серверах:
   ```bash
   systemctl is-active vpn-guard xray hysteria-server ufw certbot.timer
   ```
   (Скрипт `scripts/healthcheck.sh` делает это автоматически для обоих хостов — перед запуском замените в нём SSH-алиасы/IP на свои.)
2. Включите VPN на телефоне и проверьте внешний IP (например, через `https://ifconfig.me`) — должен отображаться IP **выходного** узла, а не моста.
3. Проверьте доступность при переключении между Wi-Fi и мобильным интернетом (при блокировке UDP переключайтесь с Hysteria2 на Vision/XHTTP).

## Частые ошибки

- **С моста не открывается интернет через VPN:** проверьте `nftables-vpn-guard.nft` на мосту (добавлен ли IP выходного узла в allowlist) и совпадение сервисного UUID `msk-bridge` на обоих серверах.
- **Не проходит TLS-подключение на `2053/tcp`:** проверьте A-запись домена, срок сертификата и права `640` на файлы в `/usr/local/etc/xray/tls/`.
- **Работает VLESS, но не работает Hysteria2:** мобильный оператор может резать UDP/QUIC — используйте TCP-профиль (Vision или XHTTP).
