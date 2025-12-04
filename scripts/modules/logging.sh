#!/bin/bash
# =============================================================================
# LOGGING MODULE
# Модуль логирования
# =============================================================================

# Уровни логирования
declare -A LOG_LEVELS=([DEBUG]=0 [INFO]=1 [WARN]=2 [ERROR]=3 [FATAL]=4)
LOG_LEVEL="${LOG_LEVEL:-INFO}"
LOG_FILE="${LOG_DIR:-/var/log/backup-system}/backup.log"

# Цвета для терминала
declare -A COLORS=(
    [DEBUG]="\033[0;36m"   # Cyan
    [INFO]="\033[0;32m"    # Green
    [WARN]="\033[0;33m"    # Yellow
    [ERROR]="\033[0;31m"   # Red
    [FATAL]="\033[1;31m"   # Bold Red
    [RESET]="\033[0m"
)

# Инициализация логирования
init_logging() {
    mkdir -p "$(dirname "$LOG_FILE")"
    touch "$LOG_FILE"
    chmod 640 "$LOG_FILE"
}

# Функция логирования
log() {
    local level="$1"
    shift
    local message="$*"
    
    # Проверка уровня логирования
    local level_num=${LOG_LEVELS[$level]:-1}
    local current_level_num=${LOG_LEVELS[$LOG_LEVEL]:-1}
    
    if [[ $level_num -lt $current_level_num ]]; then
        return 0
    fi
    
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    local log_entry="[$timestamp] [$level] $message"
    
    # Вывод в терминал с цветом
    if [[ -t 1 ]]; then
        echo -e "${COLORS[$level]}${log_entry}${COLORS[RESET]}"
    else
        echo "$log_entry"
    fi
    
    # Запись в файл
    echo "$log_entry" >> "$LOG_FILE"
}

log_debug() {
    log "DEBUG" "$@"
}

log_info() {
    log "INFO" "$@"
}

log_warn() {
    log "WARN" "$@"
}

log_error() {
    log "ERROR" "$@"
}

log_fatal() {
    log "FATAL" "$@"
    exit 1
}

# Ротация логов
rotate_logs() {
    local max_size="${1:-10485760}"  # 10MB по умолчанию
    local max_files="${2:-5}"
    
    if [[ -f "$LOG_FILE" ]]; then
        local file_size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
        
        if [[ $file_size -gt $max_size ]]; then
            for ((i=max_files-1; i>=1; i--)); do
                local prev=$((i-1))
                if [[ -f "${LOG_FILE}.$prev" ]]; then
                    mv "${LOG_FILE}.$prev" "${LOG_FILE}.$i"
                fi
            done
            
            mv "$LOG_FILE" "${LOG_FILE}.0"
            touch "$LOG_FILE"
            chmod 640 "$LOG_FILE"
            
            log_info "Log file rotated"
        fi
    fi
}

# Инициализация при загрузке модуля
init_logging
