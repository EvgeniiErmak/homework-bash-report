# homework-bash-report

Домашнее задание по курсу «Bash: основы работы и написания скриптов».

Bash-скрипт, который ежечасно (через cron) анализирует access-лог веб-сервера
и отправляет по email отчёт со статистикой за период с момента предыдущего запуска.

## Что делает скрипт

- считает топ IP-адресов по числу запросов;
- считает топ запрашиваемых URL;
- собирает ошибки веб-сервера/приложения (HTTP-коды 4xx/5xx);
- считает количество запросов по каждому HTTP-коду;
- защищён от параллельного запуска (`flock` + `trap`);
- корректно обрабатывает ротацию логов;
- указывает в письме обработанный временной диапазон;
- использует функции, `trap`, `sed` и `find`.

## Структура репозитория

- [`scripts/webreport.sh`](./scripts/webreport.sh) — основной скрипт формирования и отправки отчёта.
- [`scripts/create_and_push_repo.sh`](./scripts/create_and_push_repo.sh) — вспомогательный скрипт для создания и пуша этого репозитория на GitHub.
- [`screenshots/`](./screenshots/) — скриншоты процесса выполнения домашнего задания.

## Как это работает

1. Скрипт запускается по cron раз в час:
   ```
   0 * * * * /opt/webreport/webreport.sh >> /opt/webreport/state/cron.log 2>&1
   ```
2. При каждом запуске скрипт запоминает номер последней обработанной строки лога
   (`/opt/webreport/state/last_line.pos`) и на следующем запуске обрабатывает только новые строки.
3. Отчёт формируется в `/opt/webreport/reports/` и отправляется на email через `msmtp`.
4. Повторный/параллельный запуск блокируется через `flock`, старые отчёты (старше 30 дней)
   автоматически удаляются через `find`.

## Настройка

Конфигурация выносится в `/opt/webreport/webreport.conf` (в репозиторий не попадает,
см. `.gitignore`):

```bash
LOG_FILE="/var/log/webserver/access.log"
STATE_DIR="/opt/webreport/state"
REPORTS_DIR="/opt/webreport/reports"
LOCK_FILE="/opt/webreport/state/webreport.lock"
MSMTP_ACCOUNT="mailru"
EMAIL_TO="you@example.com"
TOP_N=10
REPORTS_KEEP_DAYS=30
```

Учётные данные почты хранятся в `/etc/msmtprc` (права `600`, тоже не в репозитории).

## Запуск вручную

```bash
/opt/webreport/webreport.sh --dry-run   # сформировать отчёт без отправки письма
/opt/webreport/webreport.sh             # обычный запуск (с отправкой письма)
```
