#!/bin/bash
# =============================================================================
# MAIN BACKUP SCRIPT
# Основной скрипт резервного копирования
# =============================================================================

set -euo pipefail

# Определение директории скрипта
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(dirname "$SCRIPT_DIR")"

# Загрузка конфигурации
CONFIG_FILE="${BASE_DIR}/config/backup.conf"
if [[ ! -f "$CONFIG_FILE" ]]; then
    echo "ERROR: Configuration file not found: $CONFIG_FILE"
    exit 1
fi
source "$CONFIG_FILE"

# Загрузка модулей
source "${SCRIPT_DIR}/modules/logging.sh"
source "${SCRIPT_DIR}/modules/encryption.sh"
source "${SCRIPT_DIR}/modules/s3_upload.sh"
source "${SCRIPT_DIR}/modules/verification.sh"
source "${SCRIPT_DIR}/modules/alerts.sh"

# -----------------------------------------------------------------------------
# Глобальные переменные
# -----------------------------------------------------------------------------
BACKUP_ID=""
BACKUP_TYPE=""
BACKUP_START_TIME=""
BACKUP_FILE=""
BACKUP_SIZE=0
BACKUP_STATUS="unknown"
ERRORS=()

# -----------------------------------------------------------------------------
# Функции
# -----------------------------------------------------------------------------

show_usage() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS]

Automated Backup System - Система резервного копирования

OPTIONS:
    -t, --type TYPE       Тип бэкапа: full|incremental (по умолчанию: auto)
    -c, --config FILE     Путь к файлу конфигурации
    -d, --dry-run         Тестовый запуск без выполнения
    -v, --verbose         Подробный вывод
    -h, --help            Показать справку

EXAMPLES:
    $(basename "$0")                    # Автоматический выбор типа
    $(basename "$0") -t full            # Принудительный полный бэкап
    $(basename "$0") -t incremental     # Инкрементальный бэкап
    $(basename "$0") --dry-run          # Тестовый запуск

EOF
}

init_backup() {
    BACKUP_ID=$(date +%Y%m%d_%H%M%S)_$$
    BACKUP_START_TIME=$(date +%s)
    
    log_info "=========================================="
    log_info "Starting backup: $BACKUP_ID"
    log_info "Backup type: $BACKUP_TYPE"
    log_info "=========================================="
    
    # Создание необходимых директорий
    mkdir -p "$BACKUP_BASE_DIR"/{full,incremental,temp}
    mkdir -p "$LOG_DIR"
    mkdir -p "$TEMP_DIR"
    
    # Проверка прав доступа
    check_permissions
    
    # Проверка свободного места
    check_disk_space
}

check_permissions() {
    local dirs_to_check=("$BACKUP_BASE_DIR" "$LOG_DIR" "$TEMP_DIR")
    
    for dir in "${dirs_to_check[@]}"; do
        if [[ ! -w "$dir" ]]; then
            log_error "No write permission for directory: $dir"
            exit 1
        fi
    done
    
    log_debug "Permission check passed"
}

check_disk_space() {
    local required_space=0
    local available_space
    
    # Оценка необходимого места
    for src_dir in $SOURCE_DIRS; do
        if [[ -d "$src_dir" ]]; then
            local dir_size=$(du -sb "$src_dir" 2>/dev/null | awk '{print $1}' || echo 0)
            required_space=$((required_space + dir_size))
        fi
    done
    
    # Добавляем 20% запас
    required_space=$((required_space * 120 / 100))
    
    # Проверка доступного места
    available_space=$(df -B1 "$BACKUP_BASE_DIR" | awk 'NR==2 {print $4}')
    
    if [[ $available_space -lt $required_space ]]; then
        log_error "Insufficient disk space. Required: $(numfmt --to=iec $required_space), Available: $(numfmt --to=iec $available_space)"
        exit 1
    fi
    
    log_debug "Disk space check passed. Required: $(numfmt --to=iec $required_space), Available: $(numfmt --to=iec $available_space)"
}

determine_backup_type() {
    if [[ -n "$BACKUP_TYPE" ]]; then
        return
    fi
    
    local current_day=$(date +%w)
    local current_time=$(date +%H:%M)
    
    # Проверка на полный бэкап
    if [[ $current_day -eq $FULL_BACKUP_DAY ]]; then
        local full_backup_hour="${FULL_BACKUP_TIME%%:*}"
        local current_hour=$(date +%H)
        
        # Проверяем, был ли уже полный бэкап сегодня
        local today=$(date +%Y%m%d)
        local last_full_backup="${BACKUP_BASE_DIR}/full/.last_backup"
        
        if [[ -f "$last_full_backup" ]]; then
            local last_full_date=$(cat "$last_full_backup")
            if [[ "$last_full_date" != "$today" ]] && [[ $current_hour -ge $full_backup_hour ]]; then
                BACKUP_TYPE="full"
                return
            fi
        else
            # Первый полный бэкап
            BACKUP_TYPE="full"
            return
        fi
    fi
    
    BACKUP_TYPE="incremental"
}

get_exclude_options() {
    local exclude_opts=""
    for pattern in $EXCLUDE_PATTERNS; do
        exclude_opts+=" --exclude='$pattern'"
    done
    echo "$exclude_opts"
}

get_last_full_backup_time() {
    local snar_file="${BACKUP_BASE_DIR}/full/.backup.snar"
    if [[ -f "$snar_file" ]]; then
        stat -c %Y "$snar_file"
    else
        echo "0"
    fi
}

perform_full_backup() {
    log_info "Starting FULL backup..."
    
    local backup_dir="${BACKUP_BASE_DIR}/full"
    local backup_name="${BACKUP_NAME}_full_${BACKUP_ID}"
    local archive_file="${backup_dir}/${backup_name}.tar.gz"
    local snar_file="${backup_dir}/.backup.snar"
    
    # Удаление старого snapshot файла для полного бэкапа
    rm -f "$snar_file"
    
    # Создание архива
    local exclude_opts=$(get_exclude_options)
    local tar_cmd="tar -czf '$archive_file' \
        --listed-incremental='$snar_file' \
        --warning=no-file-changed \
        $exclude_opts \
        $SOURCE_DIRS 2>&1"
    
    log_debug "Executing: $tar_cmd"
    
    if ! eval $tar_cmd | tee -a "$LOG_DIR/tar_output.log"; then
        log_error "Failed to create archive"
        ERRORS+=("Archive creation failed")
        return 1
    fi
    
    BACKUP_FILE="$archive_file"
    BACKUP_SIZE=$(stat -c %s "$archive_file")
    
    # Сохранение даты последнего полного бэкапа
    date +%Y%m%d > "${backup_dir}/.last_backup"
    
    log_info "Full backup created: $archive_file ($(numfmt --to=iec $BACKUP_SIZE))"
    return 0
}

perform_incremental_backup() {
    log_info "Starting INCREMENTAL backup..."
    
    local full_backup_dir="${BACKUP_BASE_DIR}/full"
    local incr_backup_dir="${BACKUP_BASE_DIR}/incremental"
    local backup_name="${BACKUP_NAME}_incr_${BACKUP_ID}"
    local archive_file="${incr_backup_dir}/${backup_name}.tar.gz"
    local snar_file="${full_backup_dir}/.backup.snar"
    local snar_copy="${incr_backup_dir}/.backup_${BACKUP_ID}.snar"
    
    # Проверка существования базового snapshot
    if [[ ! -f "$snar_file" ]]; then
        log_warn "No full backup found. Performing full backup instead."
        BACKUP_TYPE="full"
        perform_full_backup
        return $?
    fi
    
    # Копирование snapshot файла
    cp "$snar_file" "$snar_copy"
    
    # Создание инкрементального архива
    local exclude_opts=$(get_exclude_options)
    local tar_cmd="tar -czf '$archive_file' \
        --listed-incremental='$snar_copy' \
        --warning=no-file-changed \
        $exclude_opts \
        $SOURCE_DIRS 2>&1"
    
    log_debug "Executing: $tar_cmd"
    
    if ! eval $tar_cmd | tee -a "$LOG_DIR/tar_output.log"; then
        log_error "Failed to create incremental archive"
        ERRORS+=("Incremental archive creation failed")
        return 1
    fi
    
    BACKUP_FILE="$archive_file"
    BACKUP_SIZE=$(stat -c %s "$archive_file")
    
    log_info "Incremental backup created: $archive_file ($(numfmt --to=iec $BACKUP_SIZE))"
    return 0
}

perform_backup() {
    case "$BACKUP_TYPE" in
        full)
            perform_full_backup
            ;;
        incremental)
            perform_incremental_backup
            ;;
        *)
            log_error "Unknown backup type: $BACKUP_TYPE"
            exit 1
            ;;
    esac
}

encrypt_backup() {
    if [[ "$ENCRYPTION_ENABLED" != "true" ]]; then
        log_info "Encryption disabled, skipping..."
        return 0
    fi
    
    log_info "Encrypting backup..."
    
    local encrypted_file="${BACKUP_FILE}.enc"
    
    if ! encrypt_file "$BACKUP_FILE" "$encrypted_file"; then
        log_error "Encryption failed"
        ERRORS+=("Encryption failed")
        return 1
    fi
    
    # Безопасное удаление незашифрованного файла
    if [[ "$SECURE_DELETE" == "true" ]]; then
        shred -u "$BACKUP_FILE" 2>/dev/null || rm -f "$BACKUP_FILE"
    else
        rm -f "$BACKUP_FILE"
    fi
    
    BACKUP_FILE="$encrypted_file"
    BACKUP_SIZE=$(stat -c %s "$encrypted_file")
    
    log_info "Backup encrypted: $encrypted_file"
    return 0
}

upload_to_s3() {
    if [[ "$S3_ENABLED" != "true" ]]; then
        log_info "S3 upload disabled, skipping..."
        return 0
    fi
    
    log_info "Uploading to S3..."
    
    if ! s3_upload "$BACKUP_FILE" "$S3_BUCKET" "$S3_PREFIX"; then
        log_error "S3 upload failed"
        ERRORS+=("S3 upload failed")
        return 1
    fi
    
    log_info "Backup uploaded to S3"
    return 0
}

verify_backup() {
    if [[ "$VERIFICATION_ENABLED" != "true" ]]; then
        log_info "Verification disabled, skipping..."
        return 0
    fi
    
    log_info "Verifying backup..."
    
    if ! verify_backup_integrity "$BACKUP_FILE"; then
        log_error "Backup verification failed"
        ERRORS+=("Verification failed")
        return 1
    fi
    
    log_info "Backup verification passed"
    return 0
}

cleanup_old_backups() {
    log_info "Cleaning up old backups..."
    
    # Очистка локальных бэкапов
    local cutoff_date=$(date -d "-${LOCAL_RETENTION_DAYS} days" +%Y%m%d)
    
    # Удаление старых инкрементальных бэкапов
    find "${BACKUP_BASE_DIR}/incremental" -name "*.tar.gz*" -mtime +${LOCAL_RETENTION_DAYS} -delete 2>/dev/null || true
    
    # Удаление старых snapshot файлов
    find "${BACKUP_BASE_DIR}/incremental" -name "*.snar" -mtime +${LOCAL_RETENTION_DAYS} -delete 2>/dev/null || true
    
    # Сохранение только N последних полных бэкапов
    local full_backups=($(ls -t "${BACKUP_BASE_DIR}/full"/*.tar.gz* 2>/dev/null | tail -n +$((LOCAL_RETENTION_FULL_BACKUPS + 1))))
    for old_backup in "${full_backups[@]}"; do
        log_debug "Removing old full backup: $old_backup"
        rm -f "$old_backup"
    done
    
    # Очистка временных файлов
    if [[ "$CLEANUP_TEMP" == "true" ]]; then
        rm -rf "${TEMP_DIR:?}"/*
    fi
    
    log_info "Cleanup completed"
}

generate_report() {
    local end_time=$(date +%s)
    local duration=$((end_time - BACKUP_START_TIME))
    local duration_formatted=$(printf '%02d:%02d:%02d' $((duration/3600)) $(((duration%3600)/60)) $((duration%60)))
    
    local report=""
    report+="========================================\n"
    report+="BACKUP REPORT\n"
    report+="========================================\n"
    report+="Backup ID: $BACKUP_ID\n"
    report+="Type: $BACKUP_TYPE\n"
    report+="Status: $BACKUP_STATUS\n"
    report+="Start time: $(date -d @$BACKUP_START_TIME '+%Y-%m-%d %H:%M:%S')\n"
    report+="End time: $(date '+%Y-%m-%d %H:%M:%S')\n"
    report+="Duration: $duration_formatted\n"
    report+="Backup size: $(numfmt --to=iec $BACKUP_SIZE)\n"
    report+="Backup file: $BACKUP_FILE\n"
    
    if [[ ${#ERRORS[@]} -gt 0 ]]; then
        report+="\nERRORS:\n"
        for error in "${ERRORS[@]}"; do
            report+="  - $error\n"
        done
    fi
    
    report+="========================================\n"
    
    echo -e "$report" | tee -a "$LOG_DIR/backup_report_${BACKUP_ID}.txt"
    
    return 0
}

send_notifications() {
    if [[ "$ALERTS_ENABLED" != "true" ]]; then
        return 0
    fi
    
    local subject="Backup $BACKUP_STATUS: $BACKUP_ID ($BACKUP_TYPE)"
    local message="Backup ID: $BACKUP_ID\nType: $BACKUP_TYPE\nStatus: $BACKUP_STATUS\nSize: $(numfmt --to=iec $BACKUP_SIZE)"
    
    if [[ ${#ERRORS[@]} -gt 0 ]]; then
        message+="\n\nErrors:\n"
        for error in "${ERRORS[@]}"; do
            message+="- $error\n"
        done
    fi
    
    # Отправка уведомлений
    if [[ "$EMAIL_ENABLED" == "true" ]]; then
        send_email_alert "$subject" "$message"
    fi
    
    if [[ "$SLACK_ENABLED" == "true" ]]; then
        send_slack_alert "$subject" "$message"
    fi
    
    if [[ "$TELEGRAM_ENABLED" == "true" ]]; then
        send_telegram_alert "$subject" "$message"
    fi
}

# -----------------------------------------------------------------------------
# Основная логика
# -----------------------------------------------------------------------------

main() {
    local dry_run=false
    local verbose=false
    
    # Парсинг аргументов
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -t|--type)
                BACKUP_TYPE="$2"
                shift 2
                ;;
            -c|--config)
                CONFIG_FILE="$2"
                source "$CONFIG_FILE"
                shift 2
                ;;
            -d|--dry-run)
                dry_run=true
                shift
                ;;
            -v|--verbose)
                verbose=true
                LOG_LEVEL="DEBUG"
                shift
                ;;
            -h|--help)
                show_usage
                exit 0
                ;;
            *)
                echo "Unknown option: $1"
                show_usage
                exit 1
                ;;
        esac
    done
    
    # Инициализация
    determine_backup_type
    
    if [[ "$dry_run" == "true" ]]; then
        echo "DRY RUN MODE"
        echo "Backup type: $BACKUP_TYPE"
        echo "Source dirs: $SOURCE_DIRS"
        echo "Encryption: $ENCRYPTION_ENABLED"
        echo "S3 upload: $S3_ENABLED"
        exit 0
    fi
    
    # Установка trap для обработки ошибок
    trap 'BACKUP_STATUS="FAILED"; generate_report; send_notifications; exit 1' ERR
    trap 'BACKUP_STATUS="INTERRUPTED"; generate_report; send_notifications; exit 130' INT TERM
    
    init_backup
    
    # Выполнение бэкапа
    if perform_backup; then
        log_info "Backup creation successful"
    else
        BACKUP_STATUS="FAILED"
        generate_report
        send_notifications
        exit 1
    fi
    
    # Шифрование
    if ! encrypt_backup; then
        BACKUP_STATUS="FAILED"
        generate_report
        send_notifications
        exit 1
    fi
    
    # Верификация
    if ! verify_backup; then
        BACKUP_STATUS="FAILED"
        generate_report
        send_notifications
        exit 1
    fi
    
    # Загрузка в S3
    if ! upload_to_s3; then
        BACKUP_STATUS="FAILED"
        generate_report
        send_notifications
        exit 1
    fi
    
    # Очистка старых бэкапов
    cleanup_old_backups
    
    BACKUP_STATUS="SUCCESS"
    generate_report
    send_notifications
    
    log_info "Backup completed successfully!"
    exit 0
}

main "$@"
