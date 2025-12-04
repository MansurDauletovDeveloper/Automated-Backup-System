#!/bin/bash
# =============================================================================
# CRON SETUP SCRIPT
# Настройка расписания резервного копирования
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(dirname "$SCRIPT_DIR")"
BACKUP_SCRIPT="${SCRIPT_DIR}/backup.sh"
CRON_FILE="/etc/cron.d/backup-system"

# Загрузка конфигурации
CONFIG_FILE="${BASE_DIR}/config/backup.conf"
if [[ -f "$CONFIG_FILE" ]]; then
    source "$CONFIG_FILE"
fi

show_usage() {
    cat << EOF
Usage: $(basename "$0") [COMMAND]

Manage backup schedule cron jobs.

COMMANDS:
    install     Install cron jobs for backup system
    remove      Remove backup system cron jobs
    status      Show current cron configuration
    test        Test backup script without scheduling
    help        Show this help

EXAMPLES:
    sudo $(basename "$0") install
    $(basename "$0") status

EOF
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo "Error: This script must be run as root (sudo)"
        exit 1
    fi
}

install_cron() {
    check_root
    
    echo "Installing backup system cron jobs..."
    
    # Получение интервала из конфигурации
    local incremental_interval="${INCREMENTAL_INTERVAL:-6}"
    local full_backup_day="${FULL_BACKUP_DAY:-0}"
    local full_backup_time="${FULL_BACKUP_TIME:-02:00}"
    
    # Парсинг времени
    local full_hour="${full_backup_time%%:*}"
    local full_minute="${full_backup_time##*:}"
    
    # Расчёт часов для инкрементальных бэкапов
    local incr_hours=""
    for ((h=0; h<24; h+=$incremental_interval)); do
        if [[ -n "$incr_hours" ]]; then
            incr_hours+=","
        fi
        incr_hours+="$h"
    done
    
    # Создание cron файла
    cat > "$CRON_FILE" << EOF
# =============================================================================
# AUTOMATED BACKUP SYSTEM - CRON CONFIGURATION
# Generated: $(date '+%Y-%m-%d %H:%M:%S')
# =============================================================================

SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
MAILTO=root

# -----------------------------------------------------------------------------
# Инкрементальные бэкапы каждые ${incremental_interval} часов
# -----------------------------------------------------------------------------
0 ${incr_hours} * * * root ${BACKUP_SCRIPT} -t incremental >> ${LOG_DIR:-/var/log/backup-system}/cron.log 2>&1

# -----------------------------------------------------------------------------
# Полный бэкап в ${full_backup_time} по ${full_backup_day} дню недели
# (0=воскресенье, 1=понедельник, ..., 6=суббота)
# -----------------------------------------------------------------------------
${full_minute} ${full_hour} * * ${full_backup_day} root ${BACKUP_SCRIPT} -t full >> ${LOG_DIR:-/var/log/backup-system}/cron.log 2>&1

# -----------------------------------------------------------------------------
# Еженедельная верификация всех бэкапов (воскресенье в 04:00)
# -----------------------------------------------------------------------------
0 4 * * 0 root ${SCRIPT_DIR}/verify_all.sh >> ${LOG_DIR:-/var/log/backup-system}/verification.log 2>&1

# -----------------------------------------------------------------------------
# Ежедневная очистка старых логов (в 05:00)
# -----------------------------------------------------------------------------
0 5 * * * root find ${LOG_DIR:-/var/log/backup-system} -name "*.log" -mtime +30 -delete 2>/dev/null

EOF

    chmod 644 "$CRON_FILE"
    
    echo "Cron jobs installed successfully:"
    echo ""
    cat "$CRON_FILE"
    echo ""
    echo "Cron file: $CRON_FILE"
    
    # Создание скрипта верификации
    create_verify_script
    
    # Создание директории логов
    mkdir -p "${LOG_DIR:-/var/log/backup-system}"
    
    echo ""
    echo "Backup schedule:"
    echo "  - Incremental backups: every ${incremental_interval} hours"
    echo "  - Full backup: day ${full_backup_day} at ${full_backup_time}"
    echo "  - Verification: Sunday at 04:00"
}

create_verify_script() {
    local verify_script="${SCRIPT_DIR}/verify_all.sh"
    
    cat > "$verify_script" << 'EOF'
#!/bin/bash
# Верификация всех бэкапов

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(dirname "$SCRIPT_DIR")"

source "${BASE_DIR}/config/backup.conf"
source "${SCRIPT_DIR}/modules/logging.sh"
source "${SCRIPT_DIR}/modules/encryption.sh"
source "${SCRIPT_DIR}/modules/verification.sh"
source "${SCRIPT_DIR}/modules/alerts.sh"

log_info "Starting weekly backup verification..."

if verify_all_backups "$BACKUP_BASE_DIR"; then
    send_alert "info" "Weekly Verification Passed" "All backups verified successfully"
else
    send_alert "error" "Weekly Verification Failed" "Some backups failed verification"
fi

generate_verification_report "$BACKUP_BASE_DIR"
EOF

    chmod +x "$verify_script"
    echo "Created verification script: $verify_script"
}

remove_cron() {
    check_root
    
    if [[ -f "$CRON_FILE" ]]; then
        rm -f "$CRON_FILE"
        echo "Backup system cron jobs removed"
    else
        echo "No cron jobs found"
    fi
}

show_status() {
    echo "Backup System Cron Status"
    echo "========================="
    echo ""
    
    if [[ -f "$CRON_FILE" ]]; then
        echo "Cron file: $CRON_FILE"
        echo ""
        echo "Current configuration:"
        echo "----------------------"
        grep -v "^#" "$CRON_FILE" | grep -v "^$" | grep -v "^[A-Z]"
    else
        echo "No cron jobs installed"
        echo ""
        echo "Run 'sudo $(basename "$0") install' to set up scheduled backups"
    fi
    
    echo ""
    echo "Recent cron executions:"
    echo "-----------------------"
    
    if [[ -f "${LOG_DIR:-/var/log/backup-system}/cron.log" ]]; then
        tail -20 "${LOG_DIR:-/var/log/backup-system}/cron.log"
    else
        echo "No execution logs found"
    fi
}

test_backup() {
    echo "Testing backup script..."
    echo ""
    
    "$BACKUP_SCRIPT" --dry-run
    
    echo ""
    echo "Test completed. Run 'sudo $(basename "$0") install' to schedule real backups."
}

# Systemd timer альтернатива для cron
create_systemd_timer() {
    check_root
    
    local service_file="/etc/systemd/system/backup-system.service"
    local timer_file="/etc/systemd/system/backup-system.timer"
    local timer_full_file="/etc/systemd/system/backup-system-full.timer"
    
    # Service файл
    cat > "$service_file" << EOF
[Unit]
Description=Automated Backup System
After=network.target

[Service]
Type=oneshot
ExecStart=${BACKUP_SCRIPT}
User=root
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

    # Timer для инкрементальных бэкапов
    cat > "$timer_file" << EOF
[Unit]
Description=Run incremental backup every ${INCREMENTAL_INTERVAL:-6} hours

[Timer]
OnCalendar=*-*-* 0/${INCREMENTAL_INTERVAL:-6}:00:00
Persistent=true
Unit=backup-system.service

[Install]
WantedBy=timers.target
EOF

    # Timer для полных бэкапов
    local day_name
    case "${FULL_BACKUP_DAY:-0}" in
        0) day_name="Sun" ;;
        1) day_name="Mon" ;;
        2) day_name="Tue" ;;
        3) day_name="Wed" ;;
        4) day_name="Thu" ;;
        5) day_name="Fri" ;;
        6) day_name="Sat" ;;
    esac
    
    cat > "$timer_full_file" << EOF
[Unit]
Description=Run full backup weekly

[Timer]
OnCalendar=${day_name} ${FULL_BACKUP_TIME:-02:00}:00
Persistent=true
Unit=backup-system.service

[Install]
WantedBy=timers.target
EOF

    # Перезагрузка systemd и активация таймеров
    systemctl daemon-reload
    systemctl enable backup-system.timer
    systemctl enable backup-system-full.timer
    systemctl start backup-system.timer
    systemctl start backup-system-full.timer
    
    echo "Systemd timers installed and activated"
    echo ""
    systemctl list-timers backup-system*
}

# -----------------------------------------------------------------------------
# Основная логика
# -----------------------------------------------------------------------------

case "${1:-help}" in
    install)
        install_cron
        ;;
    install-systemd)
        create_systemd_timer
        ;;
    remove)
        remove_cron
        ;;
    status)
        show_status
        ;;
    test)
        test_backup
        ;;
    help|--help|-h)
        show_usage
        ;;
    *)
        echo "Unknown command: $1"
        show_usage
        exit 1
        ;;
esac
