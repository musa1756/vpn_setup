# Эксплуатация и Runbook (Operations)

## 1. Подключение по SSH

Оба VPN-сервера рекомендуется администрировать по SSH-ключам (при фильтрации порта 22 провайдером — через промежуточный jump-хост, например `jump-host`).

### Подключение (через алиасы в `~/.ssh/config`)

```bash
ssh vpn-msk   # RU Bridge (203.0.113.10)
ssh vpn-ams3  # NL Exit (198.51.100.20)
```

Прямые команды без алиасов:

```bash
# RU Bridge
ssh -J jump-host -i ~/.ssh/id_ed25519 root@203.0.113.10

# NL Exit
ssh -J jump-host -i ~/.ssh/vpn-exit_ed25519 root@198.51.100.20
```

### Рекомендуемые алиасы для `~/.ssh/config`

```sshconfig
Host vpn-msk
  HostName 203.0.113.10
  ProxyJump jump-host
  User root
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
  ControlMaster auto
  ControlPath ~/.ssh/cm-%C
  ControlPersist 10m
  ServerAliveInterval 30
  ServerAliveCountMax 3

Host vpn-ams3
  HostName 198.51.100.20
  ProxyJump jump-host
  User root
  IdentityFile ~/.ssh/vpn-exit_ed25519
  IdentitiesOnly yes
  ControlMaster auto
  ControlPath ~/.ssh/cm-%C
  ControlPersist 10m
  ServerAliveInterval 30
  ServerAliveCountMax 3
```

---

## 2. Проверка состояния

### Автоматическая проверка обоих серверов

```bash
./scripts/healthcheck.sh
```

Скрипт проверяет:
- активность `vpn-guard`, `xray`, `hysteria-server`, `ufw`, `certbot.timer`;
- использование CPU, RAM, swap и диска;
- слушающие порты;
- срок действия TLS-сертификатов;
- последние ошибки в журналах `xray` и `hysteria-server`.

### Ручной просмотр логов

```bash
# На любом из серверов:
journalctl -u xray -n 50 --no-pager
journalctl -u hysteria-server -n 50 --no-pager
journalctl -u vpn-guard --no-pager
```

---

## 3. Безопасное изменение конфигов

Перед перезапуском сервисов **всегда** валидируйте конфигурацию, чтобы не уронить рабочий VPN:

```bash
# Проверка Xray config (на обоих серверах)
/usr/local/bin/xray run -test -config /usr/local/etc/xray/config.json

# Перезапуск после успешной проверки
systemctl restart xray
systemctl status xray --no-pager
```

```bash
# Проверка и перезапуск Hysteria2
systemctl restart hysteria-server
systemctl status hysteria-server --no-pager
journalctl -u hysteria-server -n 20 --no-pager
```

```bash
# Проверка и атомарная перезагрузка nftables vpn-guard (единый путь на обоих узлах)
nft -c -f /etc/nftables.d/vpn-guard.nft
systemctl reload vpn-guard
nft list table inet vpn_guard
```

---

## 4. Обновление сертификатов Let's Encrypt

Продление происходит автоматически через `certbot.timer` за 30 дней до истечения.

Проверить сухой прогон (dry-run) на сервере:

```bash
certbot renew --dry-run --no-random-sleep-on-renew
```

На **обоих** узлах pre/post-хуки (`ufw-open-80.sh` / `ufw-close-80.sh`) временно открывают `80/tcp` только на время HTTP-01 проверки. Если сертификат продлился, deploy-хук автоматически копирует `fullchain.pem` и `privkey.pem` в `/etc/hysteria/tls/` и `/usr/local/etc/xray/tls/` с правами `640` и перезапускает сервисы:
- на MSK: `/etc/letsencrypt/renewal-hooks/deploy/vpn-reload.sh`;
- на AMS3: `/etc/letsencrypt/renewal-hooks/deploy/hysteria-reload.sh`.

---

## 5. Обновление Xray-core и Hysteria2

Обновлять лучше по очереди: сначала **AMS3**, проверить работу, затем **MSK**.

### Xray-core

```bash
# Официальный установщик (сохраняет /usr/local/etc/xray/config.json)
bash -c "$(curl -L https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install --without-geodata
# ВАЖНО: после обновления проверить, что systemd-юнит на MSK не перезаписался и права на конфиг/TLS сохранены!
/usr/local/bin/xray version
systemctl restart xray
```

> [!NOTE]
> На обоих серверах hardening вынесен в drop-in файлы `/etc/systemd/system/xray.service.d/99-hardening.conf` и `/etc/systemd/system/hysteria-server.service.d/99-hardening.conf` — они **не затираются** при обновлении через официальные установщики.

### Hysteria2

```bash
bash <(curl -fsSL https://get.hy2.sh/)
hysteria version
systemctl restart hysteria-server
```

---

## 6. Где лежат клиентские ссылки на серверах

- **MSK:** `/root/vpn-clients/` (`iphone-all.txt`, `mac-all.txt` и отдельные файлы по каждому из 4 рабочих протоколов, включая обновлённые `*-hy2.txt` с `userpass`)
- **AMS3:** `/root/vpn-clients/` (`iphone-all.txt`, `mac-all.txt` и отдельные файлы по каждому из 4 рабочих протоколов; устаревшие port-443 ссылки удалены)

---

## 7. Аварийные сценарии

1. **Пропал интернет через `MSK-*` профили, но `AMS3-*` работают:**
   - Проверить статус `xray` и `hysteria-server` на MSK (`./scripts/healthcheck.sh`).
   - Проверить связь с моста до выходного узла: `curl -vk --connect-timeout 5 https://exit.example.com:2053/` (с хоста моста, не от uid xray).
   - Проверить срок сертификата `exit.example.com` на выходном узле.
2. **Не работает только Hysteria2 (UDP), но работает VLESS (TCP):**
   - Мобильный оператор временно режет UDP/QUIC — переключиться в клиенте на `MSK-AMS3-Vision` (`443/tcp`) или `MSK-AMS3-XHTTP` (`8443/tcp`).
3. **Заблокирован порт 22 напрямую:**
   - Использовать `ssh vpn-msk` / `ssh vpn-ams3` (через `jump-host` или резервный `jump-backup`). Если оба недоступны, зайти через веб-консоль провайдера.

---

## 8. Семейные подписки (`vpn-family` + Nginx)

На MSK-мосту порт `443/tcp` обслуживает `nginx` с SNI-маршрутизацией (`configs/msk-bridge/nginx.example.conf`):
- `ya.ru` (и остальной SNI) → `127.0.0.1:10443` (`Xray Vision Reality`);
- `msk.example.com` → `127.0.0.1:18443` (HTTPS-раздача личных подписок `/s/<64-hex-токен>`).

Если открыть ссылку `/s/<токен>` в браузере (Safari / Chrome), отдаётся страница с инструкцией, QR-кодом и кнопкой **«Открыть в Happ»** (`happ://add/...`). Если ссылку открывает **Happ** (или добавить `?raw=1`), отдаётся base64-подписка с 3 профилями (`Быстрый (HY2)`, `Основной (TLS)`, `Резерв (XHTTP)`).

Управление пользователями на `vpn-msk` через `/usr/local/sbin/vpn-family` (шаблон — `scripts/vpn-family`, переменные — `/etc/vpn-family.env`):

```bash
# Добавить родственника — создаст отдельные UUID/пароль, перезапустит Xray/HY2 и выдаст ссылку + QR
ssh vpn-msk 'vpn-family add mama'

# Показать всех пользователей (без секретов)
ssh vpn-msk 'vpn-family list'

# Повторно показать ссылку и QR для существующего пользователя
ssh vpn-msk 'vpn-family show mama'

# Пересобрать все подписки без смены токенов
ssh vpn-msk 'vpn-family sync'

# Отозвать доступ (удалит из Xray, Hysteria2 и сотрёт ссылку подписки)
ssh vpn-msk 'vpn-family revoke mama'
```
