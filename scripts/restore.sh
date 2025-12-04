#!/bin/bash
# =============================================================================
# RESTORE SCRIPT
# Скрипт восстановления из бэкапа
# =============================================================================

set -euo pipefail

# Определение директории скрипта
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(dirname "$SCRIPT_DIR")"

# Загрузка конфигурации
CONFIG_FILE="${BASE_DIR}/config/backup.conf"
if [[ -f "$CONFIG_FILE" ]]; then
    source "$CONFIG_FILE"
fi

# Загрузка модулей
source "${SCRIPT_DIR}/modules/logging.sh"
source "${SCRIPT_DIR}/modules/encryption.sh"
source "${SCRIPT_DIR}/modules/s3_upload.sh"

# -----------------------------------------------------------------------------
# Переменные
# -----------------------------------------------------------------------------
RESTORE_DIR=""
BACKUP_SOURCE=""
RESTORE_MODE="full"  # full, selective, list
SELECTED_FILES=()
DRY_RUN=false
FORCE=false

# -----------------------------------------------------------------------------
# Функции
# -----------------------------------------------------------------------------

show_usage() {
    cat << EOF
Usage: $(basename "$0") [OPTIONS] <backup_source>

Restore data from backup archive.

ARGUMENTS:
    backup_source       Path to backup file or S3 URI (s3://bucket/key)

OPTIONS:
    -d, --dest DIR      Destination directory for restore (default: original location)
    -m, --mode MODE     Restore mode: full|selective|list (default: full)
    -f, --files LIST    Comma-separated list of files/dirs to restore (for selective mode)
    -l, --list          List contents of backup without restoring
    -n, --dry-run       Show what would be restored without doing it
    --force             Overwrite existing files without prompting
    -v, --verbose       Verbose output
    -h, --help          Show this help

EXAMPLES:
    # Restore full backup to original location
    $(basename "$0") /var/backups/full/backup_20231201.tar.gz.enc

    # Restore to specific directory
    $(basename "$0") -d /tmp/restore backup.tar.gz.enc

    # Selective restore
    $(basename "$0") -m selective -f "/etc/nginx,/var/www" backup.tar.gz.enc

    # List backup contents
    $(basename "$0") -l backup.tar.gz.enc

    # Restore from S3
    $(basename "$0") s3://company-backups/backups/backup_20231201.tar.gz.enc

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -d|--dest)
                RESTORE_DIR="$2"
                shift 2
                ;;
            -m|--mode)
                RESTORE_MODE="$2"
                shift 2
                ;;
            -f|--files)
                IFS=',' read -ra SELECTED_FILES <<< "$2"
                shift 2
                ;;
            -l|--list)
                RESTORE_MODE="list"
                shift
                ;;
            -n|--dry-run)
                DRY_RUN=true
                shift
                ;;
            --force)
                FORCE=true
                shift
                ;;
            -v|--verbose)
                LOG_LEVEL="DEBUG"
                shift
                ;;
            -h|--help)
                show_usage
                exit 0
                ;;
            -*)
                echo "Unknown option: $1"
                show_usage
                exit 1
                ;;
            *)
                BACKUP_SOURCE="$1"
                shift
                ;;
        esac
    done
    
    if [[ -z "$BACKUP_SOURCE" ]]; then
        echo "Error: Backup source is required"
        show_usage
        exit 1
    fi
}

download_from_s3() {
    local s3_uri="$1"
    local local_file="$2"
    
    log_info "Downloading backup from S3: $s3_uri"
    
    # Парсинг S3 URI
    local bucket=$(echo "$s3_uri" | sed 's|s3://||' | cut -d'/' -f1)
    local key=$(echo "$s3_uri" | sed 's|s3://[^/]*/||')
    
    # Проверка нахождения в Glacier
    local storage_class=$(aws s3api head-object --bucket "$bucket" --key "$key" --query 'StorageClass' --output text 2>/dev/null)
    
    if [[ "$storage_class" == "GLACIER" ]] || [[ "$storage_class" == "DEEP_ARCHIVE" ]]; then
        log_warn "Backup is in Glacier storage. Initiating restore..."
        
        local restore_status=$(s3_check_restore_status "$bucket" "$key")
        
        case "$restore_status" in
            NOT_RESTORED)
                s3_restore_from_glacier "$bucket" "$key"
                echo "Glacier restore initiated. Please wait for completion and run this command again."
                echo "You can check status with: aws s3api head-object --bucket $bucket --key $key"
                exit 0
                ;;
            IN_PROGRESS)
                echo "Glacier restore is in progress. Please wait and try again later."
                exit 0
                ;;
            RESTORED)
                log_info "Object restored from Glacier, proceeding with download..."
                ;;
        esac
    fi
    
    s3_download "$bucket" "$key" "$local_file"
    
    # Скачивание контрольной суммы
    s3_download "$bucket" "${key}.sha256" "${local_file}.sha256" 2>/dev/null || true
}

prepare_backup_file() {
    local source="$1"
    local temp_dir=$(mktemp -d)
    local backup_file=""
    
    # Проверка источника
    if [[ "$source" == s3://* ]]; then
        backup_file="${temp_dir}/backup.tar.gz.enc"
        download_from_s3 "$source" "$backup_file"
    elif [[ -f "$source" ]]; then
        backup_file="$source"
    else
        log_error "Backup source not found: $source"
        exit 1
    fi
    
    # Расшифровка если необходимо
    if [[ "$backup_file" == *.enc ]]; then
        log_info "Decrypting backup..."
        local decrypted_file="${temp_dir}/backup.tar.gz"
        
        if ! decrypt_file "$backup_file" "$decrypted_file"; then
            log_error "Failed to decrypt backup"
            rm -rf "$temp_dir"
            exit 1
        fi
        
        backup_file="$decrypted_file"
    fi
    
    echo "$backup_file"
}

list_backup_contents() {
    local archive="$1"
    
    log_info "Listing backup contents..."
    
    echo ""
    echo "=========================================="
    echo "BACKUP CONTENTS"
    echo "=========================================="
    
    tar -tzvf "$archive" | head -100
    
    local total_files=$(tar -tzf "$archive" | wc -l)
    echo ""
    echo "Total files: $total_files"
    
    if [[ $total_files -gt 100 ]]; then
        echo "(Showing first 100 files. Use 'tar -tzf <archive>' for full list)"
    fi
    
    echo "=========================================="
}

restore_full() {
    local archive="$1"
    local dest_dir="${2:-/}"
    
    log_info "Performing full restore to: $dest_dir"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would restore to: $dest_dir"
        tar -tzvf "$archive"
        return 0
    fi
    
    # Создание директории назначения
    mkdir -p "$dest_dir"
    
    # Проверка на перезапись
    if [[ "$FORCE" != "true" ]] && [[ -d "$dest_dir" ]] && [[ "$(ls -A "$dest_dir")" ]]; then
        read -p "Destination directory is not empty. Continue? [y/N] " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            log_info "Restore cancelled by user"
            exit 0
        fi
    fi
    
    # Восстановление
    log_info "Extracting files..."
    
    tar -xzf "$archive" \
        -C "$dest_dir" \
        --warning=no-timestamp \
        --preserve-permissions \
        --same-owner 2>&1 | while read line; do
            log_debug "$line"
        done
    
    if [[ $? -eq 0 ]]; then
        log_info "Full restore completed successfully"
        return 0
    else
        log_error "Restore failed"
        return 1
    fi
}

restore_selective() {
    local archive="$1"
    local dest_dir="${2:-/}"
    
    if [[ ${#SELECTED_FILES[@]} -eq 0 ]]; then
        log_error "No files specified for selective restore. Use -f option."
        exit 1
    fi
    
    log_info "Performing selective restore to: $dest_dir"
    log_info "Files to restore: ${SELECTED_FILES[*]}"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would restore:"
        for file in "${SELECTED_FILES[@]}"; do
            tar -tzf "$archive" | grep "^${file}" || echo "  (not found: $file)"
        done
        return 0
    fi
    
    mkdir -p "$dest_dir"
    
    # Восстановление выбранных файлов
    local failed=0
    for file in "${SELECTED_FILES[@]}"; do
        log_info "Restoring: $file"
        
        # Удаление ведущего слеша
        file="${file#/}"
        
        if tar -xzf "$archive" -C "$dest_dir" "$file" 2>/dev/null; then
            log_debug "Restored: $file"
        else
            log_warn "Failed to restore or not found: $file"
            ((failed++))
        fi
    done
    
    if [[ $failed -gt 0 ]]; then
        log_warn "Selective restore completed with $failed failures"
        return 1
    fi
    
    log_info "Selective restore completed successfully"
    return 0
}

restore_interactive() {
    local archive="$1"
    local dest_dir="${2:-}"
    
    echo ""
    echo "=========================================="
    echo "INTERACTIVE RESTORE"
    echo "=========================================="
    echo ""
    
    # Показать содержимое
    list_backup_contents "$archive"
    
    echo ""
    echo "Options:"
    echo "  1) Full restore"
    echo "  2) Selective restore"
    echo "  3) Exit"
    echo ""
    
    read -p "Choose option [1-3]: " choice
    
    case $choice in
        1)
            if [[ -z "$dest_dir" ]]; then
                read -p "Enter destination directory [/]: " dest_dir
                dest_dir="${dest_dir:-/}"
            fi
            restore_full "$archive" "$dest_dir"
            ;;
        2)
            read -p "Enter files/directories to restore (comma-separated): " files_input
            IFS=',' read -ra SELECTED_FILES <<< "$files_input"
            
            if [[ -z "$dest_dir" ]]; then
                read -p "Enter destination directory [/]: " dest_dir
                dest_dir="${dest_dir:-/}"
            fi
            restore_selective "$archive" "$dest_dir"
            ;;
        3)
            echo "Restore cancelled"
            exit 0
            ;;
        *)
            echo "Invalid option"
            exit 1
            ;;
    esac
}

verify_restored_data() {
    local dest_dir="$1"
    
    log_info "Verifying restored data..."
    
    local total_files=$(find "$dest_dir" -type f | wc -l)
    local total_dirs=$(find "$dest_dir" -type d | wc -l)
    local total_size=$(du -sh "$dest_dir" | awk '{print $1}')
    
    echo ""
    echo "=========================================="
    echo "RESTORE VERIFICATION"
    echo "=========================================="
    echo "Destination: $dest_dir"
    echo "Files restored: $total_files"
    echo "Directories: $total_dirs"
    echo "Total size: $total_size"
    echo "=========================================="
}

cleanup() {
    # Очистка временных файлов
    if [[ -d "${TEMP_DIR:-/tmp}/restore_$$" ]]; then
        rm -rf "${TEMP_DIR:-/tmp}/restore_$$"
    fi
}

# -----------------------------------------------------------------------------
# Основная логика
# -----------------------------------------------------------------------------

main() {
    trap cleanup EXIT
    
    parse_args "$@"
    
    log_info "=========================================="
    log_info "Starting backup restore"
    log_info "Source: $BACKUP_SOURCE"
    log_info "Mode: $RESTORE_MODE"
    log_info "=========================================="
    
    # Подготовка файла бэкапа
    local archive=$(prepare_backup_file "$BACKUP_SOURCE")
    
    # Выполнение в зависимости от режима
    case "$RESTORE_MODE" in
        list)
            list_backup_contents "$archive"
            ;;
        full)
            restore_full "$archive" "$RESTORE_DIR"
            if [[ -n "$RESTORE_DIR" ]]; then
                verify_restored_data "$RESTORE_DIR"
            fi
            ;;
        selective)
            restore_selective "$archive" "$RESTORE_DIR"
            if [[ -n "$RESTORE_DIR" ]]; then
                verify_restored_data "$RESTORE_DIR"
            fi
            ;;
        interactive)
            restore_interactive "$archive" "$RESTORE_DIR"
            ;;
        *)
            log_error "Unknown restore mode: $RESTORE_MODE"
            exit 1
            ;;
    esac
    
    log_info "Restore operation completed"
}

main "$@"
