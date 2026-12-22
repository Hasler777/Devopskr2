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

## Проверка

Сценарий аудита доставляется на сервер из репозитория и запускается там (он вызывает `sudo`,
пароль `devops` запрашивается один раз):

```bash
# [Хост] из корня репозитория
rsync -avz --exclude=.git --exclude=.env --exclude=kr2 --exclude=app ./ devops:devops-course-2026/

# [VM]
cd ~/devops-course-2026 && scripts/audit.sh; echo $?         # 0
```
