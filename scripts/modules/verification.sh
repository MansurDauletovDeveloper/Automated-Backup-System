#!/bin/bash
# =============================================================================
# VERIFICATION MODULE
# Модуль верификации бэкапов
# =============================================================================

# Зависит от: logging.sh, encryption.sh

VERIFY_TOOL="${SCRIPT_DIR:-$(dirname "${BASH_SOURCE[0]}")}/../tools/verify_checksum"

# Проверка целостности архива
verify_archive_integrity() {
    local archive_file="$1"
    
    log_debug "Verifying archive integrity: $archive_file"
    
    # Определение типа файла
    local file_type
    if [[ "$archive_file" == *.enc ]]; then
        # Зашифрованный файл - нужно сначала проверить через расшифровку
        log_debug "Encrypted archive detected"
        return verify_encrypted_archive "$archive_file"
    fi
    
    # Проверка целостности gzip
    if ! gzip -t "$archive_file" 2>/dev/null; then
        log_error "Archive is corrupted: $archive_file"
        return 1
    fi
    
    # Проверка tar структуры
    if ! tar -tzf "$archive_file" > /dev/null 2>&1; then
        log_error "Archive structure is invalid: $archive_file"
        return 1
    fi
    
    log_debug "Archive integrity verified"
    return 0
}

# Проверка зашифрованного архива
verify_encrypted_archive() {
    local encrypted_file="$1"
    local temp_decrypted=$(mktemp)
    
    log_debug "Verifying encrypted archive: $encrypted_file"
    
    # Проверка контрольной суммы зашифрованного файла
    if [[ -f "${encrypted_file}.sha256" ]]; then
        local expected=$(cat "${encrypted_file}.sha256")
        local actual=$(sha256sum "$encrypted_file" | awk '{print $1}')
        
        if [[ "$expected" != "$actual" ]]; then
            log_error "Encrypted file checksum mismatch"
            return 1
        fi
        log_debug "Encrypted file checksum verified"
    fi
    
    # Тестовая расшифровка
    if ! decrypt_file "$encrypted_file" "$temp_decrypted"; then
        log_error "Failed to decrypt archive for verification"
        rm -f "$temp_decrypted"
        return 1
    fi
    
    # Проверка расшифрованного архива
    if ! verify_archive_integrity "$temp_decrypted"; then
        rm -f "$temp_decrypted"
        return 1
    fi
    
    rm -f "$temp_decrypted"
    log_debug "Encrypted archive verified successfully"
    return 0
}

# Быстрая проверка с использованием C-утилиты
verify_checksum_fast() {
    local file="$1"
    local expected_checksum="$2"
    
    # Проверка наличия скомпилированной утилиты
    if [[ -x "$VERIFY_TOOL" ]]; then
        log_debug "Using fast C verification tool"
        local result=$("$VERIFY_TOOL" "$file" "$expected_checksum")
        if [[ "$result" == "MATCH" ]]; then
            return 0
        else
            return 1
        fi
    else
        # Fallback на sha256sum
        log_debug "Using sha256sum for verification"
        local actual=$(sha256sum "$file" | awk '{print $1}')
        if [[ "$actual" == "$expected_checksum" ]]; then
            return 0
        else
            return 1
        fi
    fi
}

# Тестовое восстановление файлов
verify_restore_test() {
    local archive_file="$1"
    local sample_percent="${2:-$VERIFY_SAMPLE_PERCENT}"
    local temp_dir=$(mktemp -d)
    
    log_info "Performing restore test (${sample_percent}% of files)"
    
    local decrypted_archive="$archive_file"
    
    # Расшифровка если необходимо
    if [[ "$archive_file" == *.enc ]]; then
        decrypted_archive="${temp_dir}/decrypted.tar.gz"
        if ! decrypt_file "$archive_file" "$decrypted_archive"; then
            log_error "Failed to decrypt archive for restore test"
            rm -rf "$temp_dir"
            return 1
        fi
    fi
    
    # Получение списка файлов в архиве
    local file_list=$(tar -tzf "$decrypted_archive" 2>/dev/null)
    local total_files=$(echo "$file_list" | wc -l)
    local sample_count=$((total_files * sample_percent / 100))
    
    if [[ $sample_count -lt 1 ]]; then
        sample_count=1
    fi
    
    log_debug "Total files in archive: $total_files, testing: $sample_count"
    
    # Выбор случайных файлов для тестирования
    local sample_files=$(echo "$file_list" | shuf -n $sample_count)
    
    local restore_dir="${temp_dir}/restore"
    mkdir -p "$restore_dir"
    
    local failed=0
    local tested=0
    
    while IFS= read -r file; do
        if [[ -n "$file" ]]; then
            # Попытка извлечения файла
            if tar -xzf "$decrypted_archive" -C "$restore_dir" "$file" 2>/dev/null; then
                ((tested++))
            else
                log_warn "Failed to extract: $file"
                ((failed++))
            fi
        fi
    done <<< "$sample_files"
    
    # Очистка
    rm -rf "$temp_dir"
    
    if [[ $failed -gt 0 ]]; then
        log_error "Restore test failed: $failed/$tested files could not be extracted"
        return 1
    fi
    
    log_info "Restore test passed: $tested files extracted successfully"
    return 0
}

# Полная верификация бэкапа
verify_backup_integrity() {
    local backup_file="$1"
    local errors=0
    
    log_info "Starting backup verification: $backup_file"
    
    # Проверка существования файла
    if [[ ! -f "$backup_file" ]]; then
        log_error "Backup file not found: $backup_file"
        return 1
    fi
    
    # Проверка контрольной суммы
    if [[ "$VERIFY_CHECKSUM" == "true" ]]; then
        log_debug "Verifying checksum..."
        local checksum_file="${backup_file}.sha256"
        
        if [[ -f "$checksum_file" ]]; then
            local expected=$(cat "$checksum_file")
            if ! verify_checksum_fast "$backup_file" "$expected"; then
                log_error "Checksum verification failed"
                ((errors++))
            else
                log_debug "Checksum verification passed"
            fi
        else
            log_warn "No checksum file found, generating one..."
            sha256sum "$backup_file" | awk '{print $1}' > "$checksum_file"
        fi
    fi
    
    # Проверка целостности архива
    if ! verify_archive_integrity "$backup_file"; then
        log_error "Archive integrity check failed"
        ((errors++))
    fi
    
    # Тестовое восстановление
    if [[ "$VERIFY_RESTORE_TEST" == "true" ]]; then
        if ! verify_restore_test "$backup_file"; then
            log_error "Restore test failed"
            ((errors++))
        fi
    fi
    
    if [[ $errors -gt 0 ]]; then
        log_error "Backup verification failed with $errors errors"
        return 1
    fi
    
    log_info "Backup verification passed"
    return 0
}

# Периодическая проверка всех бэкапов
verify_all_backups() {
    local backup_dir="${1:-$BACKUP_BASE_DIR}"
    local failed_count=0
    local total_count=0
    
    log_info "Starting verification of all backups in: $backup_dir"
    
    # Поиск всех архивов
    while IFS= read -r -d '' backup_file; do
        ((total_count++))
        log_info "Verifying backup $total_count: $(basename "$backup_file")"
        
        if ! verify_backup_integrity "$backup_file"; then
            ((failed_count++))
            log_error "Verification failed: $backup_file"
        fi
    done < <(find "$backup_dir" -type f \( -name "*.tar.gz" -o -name "*.tar.gz.enc" \) -print0)
    
    log_info "Verification complete: $total_count backups checked, $failed_count failed"
    
    if [[ $failed_count -gt 0 ]]; then
        return 1
    fi
    return 0
}

# Сравнение с исходными данными
verify_against_source() {
    local backup_file="$1"
    local source_dir="$2"
    local temp_dir=$(mktemp -d)
    
    log_info "Comparing backup with source: $source_dir"
    
    local decrypted_archive="$backup_file"
    
    # Расшифровка если необходимо
    if [[ "$backup_file" == *.enc ]]; then
        decrypted_archive="${temp_dir}/decrypted.tar.gz"
        if ! decrypt_file "$backup_file" "$decrypted_archive"; then
            rm -rf "$temp_dir"
            return 1
        fi
    fi
    
    # Извлечение архива
    local restore_dir="${temp_dir}/restore"
    mkdir -p "$restore_dir"
    
    tar -xzf "$decrypted_archive" -C "$restore_dir"
    
    # Сравнение
    local diff_output=$(diff -rq "$restore_dir" "$source_dir" 2>&1 | head -20)
    
    rm -rf "$temp_dir"
    
    if [[ -n "$diff_output" ]]; then
        log_warn "Differences found between backup and source:"
        echo "$diff_output"
        return 1
    fi
    
    log_info "Backup matches source directory"
    return 0
}

# Генерация отчёта о верификации
generate_verification_report() {
    local backup_dir="${1:-$BACKUP_BASE_DIR}"
    local report_file="${LOG_DIR:-/var/log/backup-system}/verification_report_$(date +%Y%m%d_%H%M%S).txt"
    
    {
        echo "=========================================="
        echo "BACKUP VERIFICATION REPORT"
        echo "Generated: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "=========================================="
        echo ""
        
        local total=0
        local passed=0
        local failed=0
        
        while IFS= read -r -d '' backup_file; do
            ((total++))
            echo "Backup: $(basename "$backup_file")"
            echo "  Path: $backup_file"
            echo "  Size: $(numfmt --to=iec $(stat -c %s "$backup_file"))"
            echo "  Modified: $(stat -c %y "$backup_file")"
            
            if verify_backup_integrity "$backup_file" 2>/dev/null; then
                echo "  Status: PASSED"
                ((passed++))
            else
                echo "  Status: FAILED"
                ((failed++))
            fi
            echo ""
        done < <(find "$backup_dir" -type f \( -name "*.tar.gz" -o -name "*.tar.gz.enc" \) -print0)
        
        echo "=========================================="
        echo "SUMMARY"
        echo "=========================================="
        echo "Total backups: $total"
        echo "Passed: $passed"
        echo "Failed: $failed"
        echo "=========================================="
        
    } > "$report_file"
    
    log_info "Verification report saved: $report_file"
    echo "$report_file"
}
