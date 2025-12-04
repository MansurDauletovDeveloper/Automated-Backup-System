#!/bin/bash
# =============================================================================
# S3 UPLOAD MODULE
# Модуль загрузки в AWS S3
# =============================================================================

# Зависит от: logging.sh

# Проверка AWS CLI
check_aws_cli() {
    if ! command -v aws &> /dev/null; then
        log_error "AWS CLI not installed. Please install it first."
        return 1
    fi
    
    # Проверка конфигурации
    if ! aws sts get-caller-identity &> /dev/null; then
        log_error "AWS CLI not configured. Run 'aws configure' first."
        return 1
    fi
    
    return 0
}

# Проверка существования бакета
check_bucket_exists() {
    local bucket="$1"
    
    if aws s3api head-bucket --bucket "$bucket" 2>/dev/null; then
        return 0
    else
        log_error "S3 bucket does not exist or is not accessible: $bucket"
        return 1
    fi
}

# Загрузка файла в S3
s3_upload() {
    local local_file="$1"
    local bucket="$2"
    local prefix="${3:-}"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    if ! check_bucket_exists "$bucket"; then
        return 1
    fi
    
    local filename=$(basename "$local_file")
    local s3_key="${prefix}${filename}"
    local file_size=$(stat -c %s "$local_file")
    
    log_info "Uploading to S3: s3://${bucket}/${s3_key}"
    
    # Определение метода загрузки
    local multipart_threshold=$((MULTIPART_CHUNK_SIZE * 1024 * 1024))
    
    local aws_opts="--storage-class $S3_STORAGE_CLASS"
    
    # Добавление ограничения скорости если указано
    if [[ "${UPLOAD_RATE_LIMIT:-0}" -gt 0 ]]; then
        # AWS CLI не поддерживает rate limiting напрямую
        # Используем pv для ограничения скорости
        if command -v pv &> /dev/null; then
            log_debug "Using rate-limited upload: ${UPLOAD_RATE_LIMIT}KB/s"
            pv -L "${UPLOAD_RATE_LIMIT}k" "$local_file" | \
                aws s3 cp - "s3://${bucket}/${s3_key}" $aws_opts
        else
            log_warn "pv not installed, uploading without rate limit"
            aws s3 cp "$local_file" "s3://${bucket}/${s3_key}" $aws_opts
        fi
    else
        # Стандартная загрузка с multipart для больших файлов
        if [[ $file_size -gt $multipart_threshold ]]; then
            log_debug "Using multipart upload for large file"
            aws s3 cp "$local_file" "s3://${bucket}/${s3_key}" $aws_opts \
                --expected-size "$file_size"
        else
            aws s3 cp "$local_file" "s3://${bucket}/${s3_key}" $aws_opts
        fi
    fi
    
    if [[ $? -ne 0 ]]; then
        log_error "S3 upload failed"
        return 1
    fi
    
    # Загрузка контрольной суммы
    if [[ -f "${local_file}.sha256" ]]; then
        aws s3 cp "${local_file}.sha256" "s3://${bucket}/${s3_key}.sha256" --storage-class "$S3_STORAGE_CLASS"
    fi
    
    # Верификация загрузки
    local s3_etag=$(aws s3api head-object --bucket "$bucket" --key "$s3_key" --query 'ETag' --output text 2>/dev/null)
    
    if [[ -z "$s3_etag" ]]; then
        log_error "Failed to verify S3 upload"
        return 1
    fi
    
    log_info "S3 upload completed: s3://${bucket}/${s3_key} (ETag: $s3_etag)"
    return 0
}

# Скачивание файла из S3
s3_download() {
    local bucket="$1"
    local s3_key="$2"
    local local_file="$3"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_info "Downloading from S3: s3://${bucket}/${s3_key}"
    
    aws s3 cp "s3://${bucket}/${s3_key}" "$local_file"
    
    if [[ $? -ne 0 ]]; then
        log_error "S3 download failed"
        return 1
    fi
    
    # Скачивание и проверка контрольной суммы
    if aws s3 cp "s3://${bucket}/${s3_key}.sha256" "${local_file}.sha256" 2>/dev/null; then
        local expected_checksum=$(cat "${local_file}.sha256")
        local actual_checksum=$(sha256sum "$local_file" | awk '{print $1}')
        
        if [[ "$expected_checksum" != "$actual_checksum" ]]; then
            log_error "Checksum verification failed after download"
            return 1
        fi
        log_debug "Checksum verified"
    fi
    
    log_info "S3 download completed: $local_file"
    return 0
}

# Список бэкапов в S3
s3_list_backups() {
    local bucket="$1"
    local prefix="${2:-}"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_debug "Listing backups in s3://${bucket}/${prefix}"
    
    aws s3 ls "s3://${bucket}/${prefix}" --recursive | \
        grep -E '\.(tar\.gz|tar\.gz\.enc)$' | \
        sort -k1,2
}

# Настройка lifecycle policies
s3_configure_lifecycle() {
    local bucket="$1"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_info "Configuring S3 lifecycle policies for bucket: $bucket"
    
    local lifecycle_config=$(cat << EOF
{
    "Rules": [
        {
            "ID": "BackupLifecycleRule",
            "Status": "Enabled",
            "Filter": {
                "Prefix": "${S3_PREFIX}"
            },
            "Transitions": [
                {
                    "Days": ${S3_TRANSITION_TO_IA},
                    "StorageClass": "STANDARD_IA"
                },
                {
                    "Days": ${S3_TRANSITION_TO_GLACIER},
                    "StorageClass": "GLACIER"
                }
            ],
            "Expiration": {
                "Days": ${S3_EXPIRATION}
            },
            "NoncurrentVersionTransitions": [
                {
                    "NoncurrentDays": 30,
                    "StorageClass": "GLACIER"
                }
            ],
            "NoncurrentVersionExpiration": {
                "NoncurrentDays": 90
            }
        },
        {
            "ID": "CleanupIncompleteUploads",
            "Status": "Enabled",
            "Filter": {
                "Prefix": ""
            },
            "AbortIncompleteMultipartUpload": {
                "DaysAfterInitiation": 7
            }
        }
    ]
}
EOF
)
    
    echo "$lifecycle_config" > /tmp/lifecycle-config.json
    
    aws s3api put-bucket-lifecycle-configuration \
        --bucket "$bucket" \
        --lifecycle-configuration file:///tmp/lifecycle-config.json
    
    if [[ $? -eq 0 ]]; then
        log_info "Lifecycle policies configured successfully"
        rm -f /tmp/lifecycle-config.json
        return 0
    else
        log_error "Failed to configure lifecycle policies"
        rm -f /tmp/lifecycle-config.json
        return 1
    fi
}

# Включение версионирования бакета
s3_enable_versioning() {
    local bucket="$1"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_info "Enabling versioning for bucket: $bucket"
    
    aws s3api put-bucket-versioning \
        --bucket "$bucket" \
        --versioning-configuration Status=Enabled
    
    if [[ $? -eq 0 ]]; then
        log_info "Versioning enabled successfully"
        return 0
    else
        log_error "Failed to enable versioning"
        return 1
    fi
}

# Настройка шифрования на стороне сервера
s3_configure_encryption() {
    local bucket="$1"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_info "Configuring server-side encryption for bucket: $bucket"
    
    aws s3api put-bucket-encryption \
        --bucket "$bucket" \
        --server-side-encryption-configuration '{
            "Rules": [
                {
                    "ApplyServerSideEncryptionByDefault": {
                        "SSEAlgorithm": "AES256"
                    },
                    "BucketKeyEnabled": true
                }
            ]
        }'
    
    if [[ $? -eq 0 ]]; then
        log_info "Server-side encryption configured successfully"
        return 0
    else
        log_error "Failed to configure encryption"
        return 1
    fi
}

# Удаление старых бэкапов из S3
s3_cleanup_old_backups() {
    local bucket="$1"
    local prefix="${2:-}"
    local retention_days="${3:-$S3_RETENTION_DAYS}"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_info "Cleaning up backups older than $retention_days days"
    
    local cutoff_date=$(date -d "-${retention_days} days" +%Y-%m-%d)
    
    aws s3api list-objects-v2 --bucket "$bucket" --prefix "$prefix" --query "Contents[?LastModified<='${cutoff_date}'].Key" --output text | \
        tr '\t' '\n' | \
        while read key; do
            if [[ -n "$key" ]]; then
                log_debug "Deleting old backup: $key"
                aws s3 rm "s3://${bucket}/${key}"
            fi
        done
    
    log_info "S3 cleanup completed"
    return 0
}

# Получение информации о бэкапе
s3_get_backup_info() {
    local bucket="$1"
    local s3_key="$2"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    aws s3api head-object --bucket "$bucket" --key "$s3_key" --query '{
        Size: ContentLength,
        LastModified: LastModified,
        StorageClass: StorageClass,
        ETag: ETag
    }' --output json
}

# Восстановление из Glacier
s3_restore_from_glacier() {
    local bucket="$1"
    local s3_key="$2"
    local days="${3:-7}"  # Количество дней для хранения восстановленного объекта
    local tier="${4:-Standard}"  # Expedited, Standard, or Bulk
    
    if ! check_aws_cli; then
        return 1
    fi
    
    log_info "Initiating Glacier restore for: s3://${bucket}/${s3_key}"
    
    aws s3api restore-object \
        --bucket "$bucket" \
        --key "$s3_key" \
        --restore-request "{\"Days\":${days},\"GlacierJobParameters\":{\"Tier\":\"${tier}\"}}"
    
    if [[ $? -eq 0 ]]; then
        log_info "Glacier restore initiated. Object will be available in:"
        case $tier in
            Expedited) echo "1-5 minutes" ;;
            Standard) echo "3-5 hours" ;;
            Bulk) echo "5-12 hours" ;;
        esac
        return 0
    else
        log_error "Failed to initiate Glacier restore"
        return 1
    fi
}

# Проверка статуса восстановления из Glacier
s3_check_restore_status() {
    local bucket="$1"
    local s3_key="$2"
    
    if ! check_aws_cli; then
        return 1
    fi
    
    local restore_status=$(aws s3api head-object --bucket "$bucket" --key "$s3_key" --query 'Restore' --output text 2>/dev/null)
    
    if [[ "$restore_status" == "None" ]] || [[ -z "$restore_status" ]]; then
        echo "NOT_RESTORED"
    elif [[ "$restore_status" == *"ongoing-request=\"true\""* ]]; then
        echo "IN_PROGRESS"
    elif [[ "$restore_status" == *"ongoing-request=\"false\""* ]]; then
        echo "RESTORED"
    else
        echo "UNKNOWN"
    fi
}
