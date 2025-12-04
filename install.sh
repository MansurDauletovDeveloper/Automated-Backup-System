#!/bin/bash
# =============================================================================
# INSTALLATION SCRIPT
# Скрипт установки системы резервного копирования
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $*"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $*"
}

log_step() {
    echo -e "${BLUE}==>${NC} $*"
}

# Проверка root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "This script must be run as root"
        echo "Usage: sudo $0"
        exit 1
    fi
}

# Проверка зависимостей
check_dependencies() {
    log_step "Checking dependencies..."
    
    local missing=()
    
    # Обязательные зависимости
    local required_cmds=("tar" "gzip" "openssl" "sha256sum" "find")
    
    for cmd in "${required_cmds[@]}"; do
        if ! command -v "$cmd" &> /dev/null; then
            missing+=("$cmd")
        fi
    done
    
    # Опциональные зависимости
    if ! command -v aws &> /dev/null; then
        log_warn "AWS CLI not installed. S3 features will not work."
        log_warn "Install with: curl 'https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip' -o 'awscliv2.zip' && unzip awscliv2.zip && ./aws/install"
    fi
    
    if ! command -v curl &> /dev/null; then
        log_warn "curl not installed. Some alert features may not work."
        missing+=("curl")
    fi
    
    if ! command -v shred &> /dev/null; then
        log_warn "shred not installed. Secure deletion will use rm instead."
    fi
    
    # Компилятор для C-утилиты
    if ! command -v gcc &> /dev/null; then
        log_warn "gcc not installed. Will use slower bash-based verification."
    fi
    
    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing required dependencies: ${missing[*]}"
        log_info "Install with: apt-get install ${missing[*]}"
        return 1
    fi
    
    log_info "All required dependencies are installed"
    return 0
}

# Создание директорий
create_directories() {
    log_step "Creating directories..."
    
    local dirs=(
        "/var/backups/full"
        "/var/backups/incremental"
        "/var/backups/temp"
        "/var/log/backup-system"
        "/etc/backup-system"
    )
    
    for dir in "${dirs[@]}"; do
        mkdir -p "$dir"
        chmod 700 "$dir"
        log_info "Created: $dir"
    done
}

# Копирование файлов
install_files() {
    log_step "Installing files..."
    
    local install_dir="/opt/backup-system"
    
    # Создание директории установки
    mkdir -p "$install_dir"
    
    # Копирование скриптов
    cp -r "${SCRIPT_DIR}/scripts" "$install_dir/"
    cp -r "${SCRIPT_DIR}/config" "$install_dir/"
    cp -r "${SCRIPT_DIR}/tools" "$install_dir/"
    
    # Создание bin директории
    mkdir -p "$install_dir/bin"
    
    # Установка прав выполнения
    chmod +x "$install_dir/scripts/"*.sh
    chmod +x "$install_dir/scripts/modules/"*.sh 2>/dev/null || true
    
    # Копирование конфигурации
    if [[ ! -f "/etc/backup-system/backup.conf" ]]; then
        cp "${SCRIPT_DIR}/config/backup.conf" "/etc/backup-system/"
        log_info "Configuration file installed to /etc/backup-system/backup.conf"
    else
        log_warn "Configuration file already exists, skipping..."
    fi
    
    # Создание симлинков
    ln -sf "$install_dir/scripts/backup.sh" /usr/local/bin/backup-system
    ln -sf "$install_dir/scripts/restore.sh" /usr/local/bin/backup-restore
    ln -sf "$install_dir/scripts/setup_cron.sh" /usr/local/bin/backup-schedule
    
    log_info "Commands installed: backup-system, backup-restore, backup-schedule"
}

# Компиляция C-утилит
compile_tools() {
    log_step "Compiling tools..."
    
    if command -v gcc &> /dev/null; then
        local tools_dir="/opt/backup-system/tools"
        local bin_dir="/opt/backup-system/bin"
        
        if [[ -f "${tools_dir}/verify_checksum.c" ]]; then
            gcc -O3 -Wall -o "${bin_dir}/verify_checksum" "${tools_dir}/verify_checksum.c"
            chmod +x "${bin_dir}/verify_checksum"
            log_info "Compiled: verify_checksum"
        fi
    else
        log_warn "gcc not available, skipping compilation"
    fi
}

# Генерация ключа шифрования
generate_key() {
    log_step "Setting up encryption..."
    
    local key_file="/etc/backup-system/encryption.key"
    
    if [[ -f "$key_file" ]]; then
        log_warn "Encryption key already exists at $key_file"
        read -p "Generate new key? This will require re-encrypting all backups. [y/N] " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            return 0
        fi
    fi
    
    openssl rand -base64 32 > "$key_file"
    chmod 600 "$key_file"
    
    log_info "Encryption key generated: $key_file"
    log_warn "IMPORTANT: Backup this key to a secure location!"
    log_warn "Without it, you cannot decrypt your backups."
}

# Настройка AWS
configure_aws() {
    log_step "AWS Configuration..."
    
    if ! command -v aws &> /dev/null; then
        log_warn "AWS CLI not installed, skipping AWS configuration"
        return 0
    fi
    
    if aws sts get-caller-identity &> /dev/null; then
        log_info "AWS CLI is already configured"
        
        read -p "Configure S3 bucket for backups? [y/N] " -n 1 -r
        echo
        
        if [[ $REPLY =~ ^[Yy]$ ]]; then
            read -p "Enter S3 bucket name: " bucket_name
            
            # Обновление конфигурации
            sed -i "s/S3_BUCKET=.*/S3_BUCKET=\"$bucket_name\"/" /etc/backup-system/backup.conf
            
            # Настройка bucket
            read -p "Configure lifecycle policies for this bucket? [y/N] " -n 1 -r
            echo
            if [[ $REPLY =~ ^[Yy]$ ]]; then
                /opt/backup-system/scripts/backup.sh --configure-s3 "$bucket_name" || true
            fi
        fi
    else
        log_warn "AWS CLI not configured. Run 'aws configure' to set up."
    fi
}

# Настройка расписания
setup_schedule() {
    log_step "Setting up backup schedule..."
    
    read -p "Configure automatic backups? [Y/n] " -n 1 -r
    echo
    
    if [[ $REPLY =~ ^[Nn]$ ]]; then
        log_info "Skipping schedule setup. Run 'backup-schedule install' later."
        return 0
    fi
    
    /opt/backup-system/scripts/setup_cron.sh install
}

# Тестирование
run_tests() {
    log_step "Running tests..."
    
    # Тест шифрования
    log_info "Testing encryption..."
    source /opt/backup-system/scripts/modules/encryption.sh
    if test_encryption_key; then
        log_info "Encryption test: PASSED"
    else
        log_error "Encryption test: FAILED"
        return 1
    fi
    
    # Тест dry-run
    log_info "Testing backup script (dry-run)..."
    if /opt/backup-system/scripts/backup.sh --dry-run; then
        log_info "Backup script test: PASSED"
    else
        log_warn "Backup script test: Some issues detected"
    fi
    
    log_info "All tests completed"
}

# Вывод итогов
print_summary() {
    echo ""
    echo "=========================================="
    echo "INSTALLATION COMPLETE"
    echo "=========================================="
    echo ""
    echo "Installed components:"
    echo "  - Backup scripts: /opt/backup-system/scripts/"
    echo "  - Configuration:  /etc/backup-system/backup.conf"
    echo "  - Encryption key: /etc/backup-system/encryption.key"
    echo "  - Backup storage: /var/backups/"
    echo "  - Logs:          /var/log/backup-system/"
    echo ""
    echo "Commands available:"
    echo "  backup-system     - Run backup"
    echo "  backup-restore    - Restore from backup"
    echo "  backup-schedule   - Manage backup schedule"
    echo ""
    echo "Quick start:"
    echo "  1. Edit /etc/backup-system/backup.conf to configure backup sources"
    echo "  2. Run 'backup-system --dry-run' to test configuration"
    echo "  3. Run 'backup-system -t full' for first full backup"
    echo "  4. Run 'backup-schedule install' to set up automated backups"
    echo ""
    echo "=========================================="
}

# Основная логика
main() {
    echo "=========================================="
    echo "AUTOMATED BACKUP SYSTEM INSTALLER"
    echo "=========================================="
    echo ""
    
    check_root
    
    check_dependencies || exit 1
    
    create_directories
    
    install_files
    
    compile_tools
    
    generate_key
    
    configure_aws
    
    run_tests
    
    setup_schedule
    
    print_summary
}

# Обработка аргументов
case "${1:-install}" in
    install)
        main
        ;;
    uninstall)
        log_step "Uninstalling backup system..."
        rm -rf /opt/backup-system
        rm -f /usr/local/bin/backup-system
        rm -f /usr/local/bin/backup-restore
        rm -f /usr/local/bin/backup-schedule
        rm -f /etc/cron.d/backup-system
        log_info "Uninstalled. Config and data preserved in /etc/backup-system and /var/backups"
        ;;
    --help|-h)
        echo "Usage: $0 [install|uninstall]"
        ;;
    *)
        echo "Unknown command: $1"
        echo "Usage: $0 [install|uninstall]"
        exit 1
        ;;
esac
