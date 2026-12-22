# Конфигурация виртуальной машины devops-vm

Документ позволяет восстановить конфигурацию сервера со снимка `01-clean-install`.
Команды с пометкой **[VM]** выполняются на сервере, **[Хост]** — на хостовой системе (macOS, Apple M2).

## 1. Параметры машины

| Параметр | Значение |
|---|---|
| Имя ВМ / имя узла | `devops-vm` (FQDN `devops-vm.devops.local`) |
| Средство виртуализации | VirtualBox 7.2.22 (macOS, arm64) |
| Гостевая ОС | Ubuntu Server 24.04.5 LTS, arm64 (тип `Ubuntu24_arm64`, прошивка EFI) |
| ОЗУ / ЦП | 2048 МБ / 2 ядра |
| Диск | 25 ГБ, VDI, динамически расширяемый, контроллер VirtIO SCSI |
| Учётная запись при установке | `student` (группа `sudo`) |

Хост на Apple Silicon, поэтому используется образ Ubuntu Server для ARM64. Система развёрнута из официального
облачного образа `noble-server-cloudimg-arm64.img` с первичной настройкой через cloud-init (имя узла, пользователь
`student`, `apt upgrade`). После первой загрузки cloud-init отключён (`/etc/cloud/cloud-init.disabled`), чтобы он не
менял конфигурацию SSH и сети при следующих загрузках.

## 2. Сетевые интерфейсы

| Адаптер VirtualBox | Интерфейс в ВМ | Адрес | Назначение |
|---|---|---|---|
| 1 — NAT (virtio) | `enp0s8` | `10.0.2.15/24` (DHCP) | выход в Интернет (репозитории пакетов), SSH через проброс порта |
| 2 — Host-only network `HostNet` (virtio) | `enp0s9` | `192.168.56.102/24` (DHCP) | прямой доступ с хоста: веб-сервер, SSH по имени `devops.local` |

Сеть `HostNet`: `192.168.56.0/24`, DHCP-диапазон `192.168.56.101–192.168.56.200`
(на macOS/arm64 вместо host-only adapter используется host-only network):

```bash
# [Хост]
VBoxManage hostonlynet add --name HostNet --netmask 255.255.255.0 \
  --lower-ip 192.168.56.101 --upper-ip 192.168.56.200 --enable
```

Имя на хосте — запись в `/etc/hosts` хостовой системы:

```
192.168.56.102    devops.local
```

Полное имя узла на сервере:

```bash
# [VM]
sudo hostnamectl set-hostname devops-vm
sudo sed -i 's/^127.0.1.1.*/127.0.1.1 devops-vm.devops.local devops-vm/' /etc/hosts
# если строки 127.0.1.1 нет (облачный образ) — добавить её второй строкой файла
hostname -f                                                  # devops-vm.devops.local
```

## 3. Правило проброса портов

| Имя | Протокол | Адрес хоста | Порт хоста | Адрес гостя | Порт гостя |
|---|---|---|---|---|---|
| `ssh` | TCP | 127.0.0.1 | 2222 | — | **2222** (до усиления защиты SSH — 22) |

```bash
# [Хост] после перевода sshd на порт 2222 (раздел 5)
VBoxManage controlvm devops-vm natpf1 delete ssh
VBoxManage controlvm devops-vm natpf1 "ssh,tcp,127.0.0.1,2222,,2222"
```

## 4. Учётные записи

| Имя | Группы | Аутентификация по SSH | Назначение |
|---|---|---|---|
| `student` | `student`, `sudo` | вход по SSH запрещён (`AllowUsers devops`) | создана при установке, доступ через консоль VirtualBox |
| `devops` | `devops`, `sudo`, `users` | только по ключу ed25519 | администрирование и деплой |

```bash
# [VM] под student (на снимке 01-clean-install sshd слушает порт 22, проброс 2222 -> 22)
sudo adduser devops
sudo usermod -aG sudo devops

# [Хост] отдельная ключевая пара и размещение открытого ключа
ssh-keygen -t ed25519 -C "devops-vm-key" -f ~/.ssh/devops_vm
ssh-copy-id -i ~/.ssh/devops_vm.pub -p 2222 devops@127.0.0.1
```

Права: `~devops/.ssh` — `700`, `~devops/.ssh/authorized_keys` — `600`.

Блок `~/.ssh/config` на хосте:

```
Host devops
    HostName 127.0.0.1
    Port 2222
    User devops
    IdentityFile ~/.ssh/devops_vm
    IdentitiesOnly yes
```

Отпечаток ключа хоста (ED25519), сверяется при первом подключении командой
`sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`:
`SHA256:l30Ty2V3I8FspU//zvNj6ipdy7dPtukv8Y6O8h2zZdI`.

## 5. Служба SSH

Основной файл `/etc/ssh/sshd_config` не изменяется (резервная копия `/etc/ssh/sshd_config.backup`).
Изменения — в дополнительном файле `/etc/ssh/sshd_config.d/99-hardening.conf` (владелец root, права 644):

```
Port 2222

PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
MaxAuthTries 3
LoginGraceTime 30

AllowUsers devops

X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
```

В файле `/etc/ssh/sshd_config.d/50-cloud-init.conf` строка `PasswordAuthentication yes` закомментирована:
файлы читаются в лексикографическом порядке и действует первое значение, поэтому она перекрыла бы `99-hardening.conf`.

Порядок применения (действующую сессию не закрывать, проверять в новом терминале):

```bash
# [VM]
sudo cp /etc/ssh/sshd_config /etc/ssh/sshd_config.backup
sudo nano /etc/ssh/sshd_config.d/99-hardening.conf          # содержимое выше
sudo sed -i 's/^PasswordAuthentication yes/#PasswordAuthentication yes/' /etc/ssh/sshd_config.d/50-cloud-init.conf
sudo sshd -t && echo "Конфигурация корректна"
sudo systemctl disable --now ssh.socket                     # иначе порт задаёт ssh.socket (22)
sudo systemctl enable --now ssh.service
sudo systemctl restart ssh
sudo ss -tlnp | grep sshd                                   # 0.0.0.0:2222
# [Хост] изменить проброс порта (раздел 3) и проверить: ssh devops
```

Проверка действующих значений: `sudo sshd -T | grep -Ei '^(port|permitrootlogin|passwordauthentication|maxauthtries|allowusers)'`.

## 6. Правила межсетевого экрана

Политики: `deny (incoming)`, `allow (outgoing)`, `disabled (routed)`. Журналирование: `medium`.

| Порт | Действие | Комментарий |
|---|---|---|
| 2222/tcp | LIMIT | SSH rate-limited (блокировка источника при ≥ 6 соединениях за 30 с) |
| 80/tcp | ALLOW | HTTP |
| 443/tcp | ALLOW | HTTPS |

(Те же правила для IPv6.) Разрешающее правило для SSH создаётся **до** включения:

```bash
# [VM]
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw limit 2222/tcp comment 'SSH rate-limited'
sudo ufw allow 80/tcp comment 'HTTP'
sudo ufw allow 443/tcp comment 'HTTPS'
sudo ufw enable
sudo ufw logging medium
sudo ufw status verbose
```

## 7. Снимки состояния

| Снимок | Момент создания |
|---|---|
| `01-clean-install` | после установки и `apt upgrade`, машина выключена, 13.11.2026 |
| `02-keys-configured` | создан пользователь `devops`, настроен вход по ключу, 13.11.2026 |
| `03-ssh-hardened` | применён `99-hardening.conf`, SSH на порту 2222, 13.11.2026 |

## 8. Веб-сервер

| Параметр | Значение |
|---|---|
| Пакет | `nginx` из репозитория Ubuntu (1.24.0), служба `nginx` включена в автозапуск |
| Конфигурация ресурса | `/etc/nginx/sites-available/devops-site`, ссылка в `/etc/nginx/sites-enabled/`; ссылка `default` удалена |
| Каталог ресурса | `/var/www/devops-site`, владелец `devops:devops`, каталоги `755`, файлы `644` |
| Сертификат | `/etc/ssl/certs/devops.crt`, `root:root`, `644`, самоподписанный, SAN `DNS:devops.local`, срок 365 дней (до 13.11.2027) |
| Закрытый ключ | `/etc/ssl/private/devops.key`, `root:root`, `600` (в репозиторий не добавляется) |
| Журналы | `/var/log/nginx/devops-site.access.log`, `/var/log/nginx/devops-site.error.log` |
| Порты | 80 (перенаправление 301 на HTTPS), 443 (TLSv1.2, TLSv1.3); правила UFW из раздела 6 |

```bash
# [VM]
sudo apt update && sudo apt install -y nginx rsync
sudo mkdir -p /var/www/devops-site
sudo chown -R devops:devops /var/www/devops-site
sudo openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout /etc/ssl/private/devops.key -out /etc/ssl/certs/devops.crt \
  -subj "/CN=devops.local" -addext "subjectAltName=DNS:devops.local"
sudo chmod 600 /etc/ssl/private/devops.key                  # явно, проверяется audit.sh
sudo nano /etc/nginx/sites-available/devops-site             # содержимое ниже
sudo ln -s /etc/nginx/sites-available/devops-site /etc/nginx/sites-enabled/
sudo rm /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

`/etc/nginx/sites-available/devops-site`:

```nginx
server {
    listen 80;
    listen [::]:80;
    server_name devops.local;

    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    listen [::]:443 ssl;

    server_name devops.local;

    ssl_certificate     /etc/ssl/certs/devops.crt;
    ssl_certificate_key /etc/ssl/private/devops.key;
    ssl_protocols       TLSv1.2 TLSv1.3;

    root /var/www/devops-site;
    index index.html;

    location / {
        try_files $uri $uri/ =404;
    }

    error_page 404 /404.html;

    access_log /var/log/nginx/devops-site.access.log;
    error_log /var/log/nginx/devops-site.error.log;
}
```

Доставка содержимого и доверие к сертификату на хосте:

```bash
# [Хост] macOS: штатный openrsync не поддерживает --chmod, нужен rsync 3.x
brew install rsync
scp devops:/etc/ssl/certs/devops.crt ~/devops.crt
scripts/deploy.sh                                            # rsync site/ -> /var/www/devops-site, проверка HTTPS
```

Снимок `04-nginx-https` — после настройки HTTPS, 13.11.2026.

## 9. Контейнеризация

| Параметр | Значение |
|---|---|
| Docker Engine | 29.9.3 из официального репозитория `download.docker.com` (пакеты `docker-ce`, `docker-ce-cli`, `containerd.io`, `docker-buildx-plugin`, `docker-compose-plugin`); Compose v5.7.1 |
| Участники группы `docker` | `devops` (имеет `sudo`; членство в `docker` равносильно правам root) |
| Проект на сервере | `~devops/app` (= `app/` репозитория, доставляется `rsync --exclude=.env`) |
| Секреты | `~devops/app/.env`, владелец `devops`, права `600`, только на сервере, в репозитории — `app/.env.example` |
| Сервисы | `app` (образ `devops-app:1.0`, пользователь `app`, gunicorn на 5000), `db` (`postgres:16-alpine`, healthcheck `pg_isready`) |
| Публикуемые порты | `127.0.0.1:5000 -> app:5000`; порт 5432 не публикуется |
| Сеть / том | пользовательская сеть `app_backend`; именованный том `app_db_data` -> `/var/lib/postgresql/data` |
| Автозапуск | `restart: unless-stopped` для обоих сервисов |

```bash
# [VM] установка Docker Engine (официальная инструкция для Ubuntu)
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
sudo tee /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker devops                               # затем новая SSH-сессия

# [Хост] доставка проекта
rsync -avz --delete --exclude=.env app/ devops:app/

# [VM] секрет и запуск
cd ~/app
# Только при создании нового проекта. Для существующего тома нужен прежний пароль.
if [ ! -e .env ]; then
    (umask 077 && set -C && sed "s/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=$(openssl rand -hex 16)/" .env.example > .env)
fi
chmod 600 .env
docker compose up -d --build
docker compose ps                                            # db (healthy)
```

Обратный прокси-сервер — расположение в HTTPS-блоке `/etc/nginx/sites-available/devops-site`
(перед `error_page`), применяется `sudo nginx -t && sudo systemctl reload nginx`:

```nginx
    location /app/ {
        proxy_pass http://127.0.0.1:5000/;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
```

Проверка с хоста: `curl --cacert ~/devops.crt https://devops.local/app/`.
Снимок `05-docker-compose` — 13.11.2026.

## Проверка

Сценарий аудита доставляется на сервер из репозитория и запускается там (он вызывает `sudo`,
пароль `devops` запрашивается один раз):

```bash
# [Хост] из корня репозитория
rsync -avz --exclude=.git --exclude=.env --exclude=kr2 --exclude=app ./ devops:devops-course-2026/

# [VM]
cd ~/devops-course-2026 && scripts/audit.sh; echo $?         # 0
```

Раздел [6] сценария относится к контрольной работе № 2 (проект `~/kr2`, ресурс `stats.devops.local`):
до её выполнения он завершается проверками FAIL, и общий код возврата равен 1.
