#!/bin/bash
# =============================================================================
# ENCRYPTION MODULE
# Модуль шифрования AES-256
# =============================================================================

# Зависит от: logging.sh

# Получение ключа шифрования
get_encryption_key() {
    # Приоритет: переменная окружения > файл ключа
    if [[ -n "${BACKUP_ENCRYPTION_KEY:-}" ]]; then
        echo "$BACKUP_ENCRYPTION_KEY"
        return 0
    fi
    
    if [[ -f "$ENCRYPTION_KEY_FILE" ]]; then
        cat "$ENCRYPTION_KEY_FILE"
        return 0
    fi
    
    log_error "Encryption key not found. Set BACKUP_ENCRYPTION_KEY or create $ENCRYPTION_KEY_FILE"
    return 1
}

# Генерация нового ключа шифрования
generate_encryption_key() {
    local key_file="${1:-$ENCRYPTION_KEY_FILE}"
    local key_dir=$(dirname "$key_file")
    
    mkdir -p "$key_dir"
    
    # Генерация 256-битного ключа
    openssl rand -base64 32 > "$key_file"
    chmod 600 "$key_file"
    
    log_info "Encryption key generated: $key_file"
    echo "IMPORTANT: Store this key securely! Without it, you cannot decrypt backups."
}

# Шифрование файла
encrypt_file() {
    local input_file="$1"
    local output_file="$2"
    local key
    
    if [[ ! -f "$input_file" ]]; then
        log_error "Input file not found: $input_file"
        return 1
    fi
    
    key=$(get_encryption_key) || return 1
    
    log_debug "Encrypting file: $input_file"
    
    # Генерация случайного IV
    local iv=$(openssl rand -hex 16)
    
    # Шифрование с использованием AES-256-CBC
    # IV сохраняется в начале файла
    {
        echo "$iv"
        openssl enc -aes-256-cbc \
            -salt \
            -pbkdf2 \
            -iter 100000 \
            -in "$input_file" \
            -pass "pass:$key" \
            -iv "$iv" \
            2>/dev/null
    } > "$output_file"
    
    if [[ $? -ne 0 ]]; then
        log_error "Encryption failed for: $input_file"
        rm -f "$output_file"
        return 1
    fi
    
    # Создание контрольной суммы
    local checksum=$(sha256sum "$output_file" | awk '{print $1}')
    echo "$checksum" > "${output_file}.sha256"
    
    log_debug "File encrypted successfully: $output_file"
    return 0
}

# Расшифровка файла
decrypt_file() {
    local input_file="$1"
    local output_file="$2"
    local key
    
    if [[ ! -f "$input_file" ]]; then
        log_error "Encrypted file not found: $input_file"
        return 1
    fi
    
    key=$(get_encryption_key) || return 1
    
    log_debug "Decrypting file: $input_file"
    
    # Проверка контрольной суммы
    if [[ -f "${input_file}.sha256" ]]; then
        local expected_checksum=$(cat "${input_file}.sha256")
        local actual_checksum=$(sha256sum "$input_file" | awk '{print $1}')
        
        if [[ "$expected_checksum" != "$actual_checksum" ]]; then
            log_error "Checksum verification failed! File may be corrupted."
            return 1
        fi
        log_debug "Checksum verified"
    fi
    
    # Извлечение IV из первой строки
    local iv=$(head -n 1 "$input_file")
    
    # Расшифровка (пропуская первую строку с IV)
    tail -n +2 "$input_file" | openssl enc -aes-256-cbc -d \
        -salt \
        -pbkdf2 \
        -iter 100000 \
        -pass "pass:$key" \
        -iv "$iv" \
        -out "$output_file" \
        2>/dev/null
    
    if [[ $? -ne 0 ]]; then
        log_error "Decryption failed for: $input_file"
        rm -f "$output_file"
        return 1
    fi
    
    log_debug "File decrypted successfully: $output_file"
    return 0
}

# Проверка возможности расшифровки (тест ключа)
test_encryption_key() {
    local test_file=$(mktemp)
    local encrypted_file="${test_file}.enc"
    local decrypted_file="${test_file}.dec"
    
    echo "test_encryption_data_$(date +%s)" > "$test_file"
    
    if encrypt_file "$test_file" "$encrypted_file" && \
       decrypt_file "$encrypted_file" "$decrypted_file" && \
       diff -q "$test_file" "$decrypted_file" > /dev/null; then
        log_debug "Encryption key test passed"
        rm -f "$test_file" "$encrypted_file" "$decrypted_file" "${encrypted_file}.sha256"
        return 0
    else
        log_error "Encryption key test failed"
        rm -f "$test_file" "$encrypted_file" "$decrypted_file" "${encrypted_file}.sha256"
        return 1
    fi
}

# Ротация ключей
rotate_encryption_key() {
    local old_key_file="$ENCRYPTION_KEY_FILE"
    local new_key_file="${ENCRYPTION_KEY_FILE}.new"
    local backup_dir="${1:-$BACKUP_BASE_DIR}"
    
    log_warn "Starting encryption key rotation. This will re-encrypt all existing backups."
    
    # Генерация нового ключа
    generate_encryption_key "$new_key_file"
    
    # Сохранение старого ключа
    local old_key=$(get_encryption_key)
    
    # Переключение на новый ключ
    mv "$old_key_file" "${old_key_file}.old"
    mv "$new_key_file" "$old_key_file"
    
    # Перешифровка существующих бэкапов
    local failed_count=0
    for encrypted_file in $(find "$backup_dir" -name "*.enc" -type f); do
        log_info "Re-encrypting: $encrypted_file"
        
        local temp_decrypted=$(mktemp)
        
        # Расшифровка старым ключом
        BACKUP_ENCRYPTION_KEY="$old_key" decrypt_file "$encrypted_file" "$temp_decrypted"
        
        if [[ $? -eq 0 ]]; then
            # Шифрование новым ключом
            encrypt_file "$temp_decrypted" "${encrypted_file}.new"
            
            if [[ $? -eq 0 ]]; then
                mv "${encrypted_file}.new" "$encrypted_file"
                mv "${encrypted_file}.new.sha256" "${encrypted_file}.sha256"
            else
                ((failed_count++))
            fi
        else
            ((failed_count++))
        fi
        
        rm -f "$temp_decrypted"
    done
    
    if [[ $failed_count -gt 0 ]]; then
        log_error "Key rotation completed with $failed_count failures"
        return 1
    fi
    
    # Безопасное удаление старого ключа
    shred -u "${old_key_file}.old" 2>/dev/null || rm -f "${old_key_file}.old"
    
    log_info "Encryption key rotation completed successfully"
    return 0
}
