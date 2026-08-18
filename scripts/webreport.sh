#!/bin/bash
#
# webreport.sh — почасовой отчёт по логам веб-сервера с отправкой на email.
#
# Формирует отчёт по НОВЫМ строкам лога (с момента предыдущего запуска):
#   - топ IP-адресов по числу запросов;
#   - топ запрашиваемых URL;
#   - ошибки веб-сервера/приложения (HTTP-коды >= 400);
#   - распределение HTTP-кодов ответов с количеством.
#
# Скрипт защищён от параллельного запуска (lock-файл + trap на выход).
#
# Использование:
#   webreport.sh            — обычный запуск (для cron)
#   webreport.sh --dry-run  — сформировать отчёт, но не отправлять почту
#
# Автор: EvgeniiErmak

set -euo pipefail

# --------------------------------------------------------------------------
# Конфигурация
# --------------------------------------------------------------------------

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
CONFIG_FILE="${WEBREPORT_CONFIG:-/opt/webreport/webreport.conf}"

if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
else
    echo "Конфигурационный файл $CONFIG_FILE не найден" >&2
    exit 1
fi

# Значения по умолчанию (если не переопределены в конфиге)
LOG_FILE="${LOG_FILE:-/var/log/webserver/access.log}"
STATE_DIR="${STATE_DIR:-/opt/webreport/state}"
REPORTS_DIR="${REPORTS_DIR:-/opt/webreport/reports}"
LOCK_FILE="${LOCK_FILE:-/opt/webreport/state/webreport.lock}"
POS_FILE="${STATE_DIR}/last_line.pos"
MSMTP_ACCOUNT="${MSMTP_ACCOUNT:-mailru}"
EMAIL_TO="${EMAIL_TO:?EMAIL_TO не задан в конфиге}"
TOP_N="${TOP_N:-10}"
REPORTS_KEEP_DAYS="${REPORTS_KEEP_DAYS:-30}"

DRY_RUN=0
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=1

TS="$(date '+%Y-%m-%d_%H-%M-%S')"
REPORT_FILE="${REPORTS_DIR}/report_${TS}.txt"
LOCK_ACQUIRED=0
LOCK_FD=200

mkdir -p "$STATE_DIR" "$REPORTS_DIR"

# --------------------------------------------------------------------------
# Функции
# --------------------------------------------------------------------------

log_msg() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"
}

# Снять lock и убрать за собой при любом завершении скрипта
cleanup() {
    local exit_code=$?
    if [[ "$LOCK_ACQUIRED" -eq 1 ]]; then
        flock -u "$LOCK_FD" 2>/dev/null || true
        exec 200>&- 2>/dev/null || true
        log_msg "Lock снят."
    fi
    exit "$exit_code"
}

trap cleanup EXIT
trap 'log_msg "Получен сигнал прерывания, завершаем работу."; exit 130' INT TERM

# Предотвращение параллельного запуска через flock
acquire_lock() {
    exec 200>"$LOCK_FILE"
    if ! flock -n "$LOCK_FD"; then
        log_msg "Другой экземпляр скрипта уже выполняется. Выход."
        exit 1
    fi
    LOCK_ACQUIRED=1
    log_msg "Lock получен ($LOCK_FILE)."
}

# Определить диапазон новых строк лога с прошлого запуска.
# Обрабатывает ротацию логов: если файл стал короче сохранённой позиции —
# считаем, что произошла ротация, и читаем с начала.
extract_new_lines() {
    local total_lines last_pos
    total_lines=$(wc -l < "$LOG_FILE")

    if [[ -f "$POS_FILE" ]]; then
        last_pos=$(cat "$POS_FILE")
    else
        last_pos=0
    fi

    if [[ "$last_pos" -gt "$total_lines" ]]; then
        log_msg "Обнаружена ротация лога (было $last_pos строк, стало $total_lines). Читаем с начала."
        last_pos=0
    fi

    local start=$((last_pos + 1))

    if [[ "$start" -gt "$total_lines" ]]; then
        NEW_LINES_FILE="${STATE_DIR}/.new_lines.tmp"
        : > "$NEW_LINES_FILE"
    else
        NEW_LINES_FILE="${STATE_DIR}/.new_lines.tmp"
        sed -n "${start},${total_lines}p" "$LOG_FILE" > "$NEW_LINES_FILE"
    fi

    echo "$total_lines" > "$POS_FILE"
    NEW_LINES_COUNT=$(wc -l < "$NEW_LINES_FILE")
}

# Диапазон времени обработанных записей (первая и последняя запись в выборке)
get_time_range() {
    if [[ "$NEW_LINES_COUNT" -eq 0 ]]; then
        TIME_RANGE="Новых записей нет"
        return
    fi
    local first_ts last_ts
    first_ts=$(head -n 1 "$NEW_LINES_FILE" | grep -oP '\[\K[^\]]+' || echo "?")
    last_ts=$(tail -n 1 "$NEW_LINES_FILE" | grep -oP '\[\K[^\]]+' || echo "?")
    TIME_RANGE="${first_ts} — ${last_ts}"
}

top_ips() {
    awk '{print $1}' "$NEW_LINES_FILE" | sort | uniq -c | sort -rn | head -n "$TOP_N" \
        | awk '{printf "  %-6s %s\n", $1, $2}'
}

top_urls() {
    # Извлекаем URL из запроса вида: "METHOD /url HTTP/1.1"
    sed -n 's/.*"[A-Z]* \([^ ]*\) HTTP[^"]*".*/\1/p' "$NEW_LINES_FILE" \
        | sort | uniq -c | sort -rn | head -n "$TOP_N" \
        | awk '{printf "  %-6s %s\n", $1, $2}'
}

http_codes_summary() {
    awk '{print $9}' "$NEW_LINES_FILE" | grep -E '^[0-9]{3}$' \
        | sort | uniq -c | sort -rn \
        | awk '{printf "  %-6s код %s\n", $1, $2}'
}

errors_section() {
    local errors
    errors=$(awk '$9 ~ /^[45][0-9][0-9]$/' "$NEW_LINES_FILE")
    if [[ -z "$errors" ]]; then
        echo "  Ошибок (HTTP 4xx/5xx) не обнаружено."
    else
        echo "$errors" | awk '{
            req=""
            for (i=6; i<=8; i++) req = req " " $i
            printf "  [%s] %s %s\n", $9, $1, req
        }' | sed 's/  */ /g; s/^ //' | sed 's/^/  /' | head -n 30
        local total
        total=$(echo "$errors" | wc -l)
        if [[ "$total" -gt 30 ]]; then
            echo "  ... показаны первые 30 из $total ошибок"
        fi
    fi
}

build_report() {
    {
        echo "===================================================="
        echo " Отчёт о работе веб-сервера"
        echo " Хост:               $(hostname)"
        echo " Лог-файл:           $LOG_FILE"
        echo " Обработанный период: $TIME_RANGE"
        echo " Сформирован:        $(date '+%Y-%m-%d %H:%M:%S %z')"
        echo " Новых записей:      $NEW_LINES_COUNT"
        echo "===================================================="
        echo
        echo "---- Топ IP-адресов по числу запросов ----"
        if [[ "$NEW_LINES_COUNT" -gt 0 ]]; then top_ips; else echo "  нет данных"; fi
        echo
        echo "---- Топ запрашиваемых URL ----"
        if [[ "$NEW_LINES_COUNT" -gt 0 ]]; then top_urls; else echo "  нет данных"; fi
        echo
        echo "---- HTTP-коды ответов (количество) ----"
        if [[ "$NEW_LINES_COUNT" -gt 0 ]]; then http_codes_summary; else echo "  нет данных"; fi
        echo
        echo "---- Ошибки веб-сервера/приложения (4xx/5xx) ----"
        if [[ "$NEW_LINES_COUNT" -gt 0 ]]; then errors_section; else echo "  нет данных"; fi
        echo
        echo "===================================================="
    } > "$REPORT_FILE"
}

send_report() {
    if [[ "$DRY_RUN" -eq 1 ]]; then
        log_msg "Режим --dry-run: письмо не отправляется. Отчёт: $REPORT_FILE"
        return
    fi
    local subject="Отчёт веб-сервера $(hostname) — ${TIME_RANGE}"
    if ! msmtp -a "$MSMTP_ACCOUNT" -t <<EOF
To: ${EMAIL_TO}
Subject: ${subject}
Content-Type: text/plain; charset=UTF-8

$(cat "$REPORT_FILE")
EOF
    then
        log_msg "ОШИБКА: не удалось отправить письмо."
        return 1
    fi
    log_msg "Письмо отправлено на ${EMAIL_TO}."
}

# Удаляем старые файлы отчётов (старше REPORTS_KEEP_DAYS дней)
cleanup_old_reports() {
    find "$REPORTS_DIR" -type f -name 'report_*.txt' -mtime "+${REPORTS_KEEP_DAYS}" -print -delete
}

# --------------------------------------------------------------------------
# Основная логика
# --------------------------------------------------------------------------

main() {
    log_msg "Запуск webreport.sh"

    if [[ ! -r "$LOG_FILE" ]]; then
        log_msg "ОШИБКА: лог-файл $LOG_FILE недоступен для чтения."
        exit 1
    fi

    acquire_lock
    extract_new_lines
    get_time_range
    build_report
    send_report
    cleanup_old_reports
    rm -f "$NEW_LINES_FILE"

    log_msg "Готово. Отчёт сохранён: $REPORT_FILE"
}

main "$@"
