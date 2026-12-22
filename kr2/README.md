# Контрольная работа № 2 · Вариант 3

Приложение Flask считает посещения в Redis. Для доступа через Nginx используется имя stats.devops.local. Сервис слушает порт 8003 на loopback ВМ. Порт Redis доступен только в сети Compose.

## Развёртывание

1. Скопируйте содержимое каталога kr2 в ~/kr2 на ВМ. При повторной доставке исключите .env из синхронизации.
2. При первом запуске в ~/kr2 создайте локальный файл окружения. Сохраните уже заданный пароль при обновлении.

~~~bash
(umask 077 && set -C && printf 'REDIS_PASSWORD=%s\n' "$(openssl rand -hex 32)" > .env)
chmod 600 .env
unset REDIS_PASSWORD
docker compose config --quiet
docker compose up -d --build
docker compose ps
curl -fsS http://127.0.0.1:8003/health
~~~

3. Добавьте на хосте имя stats.devops.local для IP-адреса ВМ. На сервере выпустите сертификат, установите конфигурацию [nginx.conf](nginx.conf) и проверьте её перед применением.

~~~bash
sudo openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout /etc/ssl/private/kr2.key -out /etc/ssl/certs/kr2.crt \
  -subj '/CN=stats.devops.local' -addext 'subjectAltName=DNS:stats.devops.local'
sudo chmod 600 /etc/ssl/private/kr2.key
sudo install -m 644 nginx.conf /etc/nginx/sites-available/kr2
sudo ln -s /etc/nginx/sites-available/kr2 /etc/nginx/sites-enabled/kr2
sudo nginx -t && sudo systemctl reload nginx
~~~

4. Перенесите на хост только открытый сертификат kr2.crt. Выполните в каталоге с ним следующие проверки.

~~~bash
curl --cacert kr2.crt https://stats.devops.local/
curl --cacert kr2.crt https://stats.devops.local/health
curl --cacert kr2.crt https://stats.devops.local/whoami
~~~

После остановки через docker compose down и повторного запуска том redis_data сохраняет значение счётчика. Для полной проверки запустите на сервере scripts/audit.sh из ветки kr2/variant-3.
