# Automated Backup System

Надёжная система резервного копирования с инкрементальными бэкапами и шифрованием AES-256.

## 🚀 Возможности

- **Инкрементальные бэкапы** каждые 6 часов (настраивается)
- **Полные бэкапы** раз в неделю
- **Шифрование AES-256** перед отправкой
- **Хранение в AWS S3** с lifecycle policies
- **Автоматическая верификация** бэкапов
- **Алерты при ошибках** (Email, Slack, Telegram)
- **Быстрое восстановление** данных

## 📋 Требования

### Обязательные
- Linux (Ubuntu 18.04+, CentOS 7+, Debian 9+)
- Bash 4.0+
- OpenSSL
- tar, gzip

### Опциональные
- AWS CLI (для S3)
- GCC (для компиляции C-утилит)
- curl (для уведомлений)

## 🛠 Установка

### Быстрая установка

```bash
git clone https://github.com/your-repo/backup-system.git
cd backup-system
sudo ./install.sh
```

### Ручная установка

```bash
# 1. Копирование файлов
sudo mkdir -p /opt/backup-system
sudo cp -r scripts config tools /opt/backup-system/

# 2. Создание директорий
sudo mkdir -p /var/backups/{full,incremental,temp}
sudo mkdir -p /var/log/backup-system
sudo mkdir -p /etc/backup-system

# 3. Копирование конфигурации
sudo cp config/backup.conf /etc/backup-system/

# 4. Генерация ключа шифрования
sudo openssl rand -base64 32 > /etc/backup-system/encryption.key
sudo chmod 600 /etc/backup-system/encryption.key

# 5. Установка прав
sudo chmod +x /opt/backup-system/scripts/*.sh

# 6. Создание симлинков
sudo ln -sf /opt/backup-system/scripts/backup.sh /usr/local/bin/backup-system
sudo ln -sf /opt/backup-system/scripts/restore.sh /usr/local/bin/backup-restore
```

## ⚙️ Конфигурация

Редактируйте `/etc/backup-system/backup.conf`:

```bash
# Директории для бэкапа
SOURCE_DIRS="/home/data /var/www /etc /opt/applications"

# Исключения
EXCLUDE_PATTERNS="*.tmp *.log *.cache node_modules .git"

# AWS S3
S3_ENABLED=true
S3_BUCKET="company-backups"
S3_REGION="us-east-1"

# Шифрование
ENCRYPTION_ENABLED=true
ENCRYPTION_KEY_FILE="/etc/backup-system/encryption.key"

# Расписание
INCREMENTAL_INTERVAL=6  # часов
FULL_BACKUP_DAY=0       # воскресенье
```

### Настройка AWS

1. Установите AWS CLI:
```bash
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip awscliv2.zip
sudo ./aws/install
```

2. Настройте credentials:
```bash
aws configure
```

3. Создайте S3 bucket:
```bash
aws s3 mb s3://your-backup-bucket
```

4. Примените IAM политику (см. `aws/iam-policy.json`)

5. Настройте lifecycle policies:
```bash
aws s3api put-bucket-lifecycle-configuration \
    --bucket your-backup-bucket \
    --lifecycle-configuration file://aws/lifecycle-policy.json
```

## 📖 Использование

### Запуск бэкапа

```bash
# Автоматический выбор типа (full/incremental)
backup-system

# Принудительный полный бэкап
backup-system -t full

# Инкрементальный бэкап
backup-system -t incremental

# Тестовый запуск (без выполнения)
backup-system --dry-run
```

### Восстановление

```bash
# Полное восстановление
backup-restore /var/backups/full/backup_20231201.tar.gz.enc

# Восстановление в указанную директорию
backup-restore -d /tmp/restore backup.tar.gz.enc

# Выборочное восстановление
backup-restore -m selective -f "/etc/nginx,/var/www" backup.tar.gz.enc

# Просмотр содержимого бэкапа
backup-restore -l backup.tar.gz.enc

# Восстановление из S3
backup-restore s3://company-backups/backups/backup_20231201.tar.gz.enc
```

### Настройка расписания

```bash
# Установка cron jobs
sudo backup-schedule install

# Проверка статуса
backup-schedule status

# Удаление расписания
sudo backup-schedule remove
```

## 📊 Мониторинг

### Логи

```bash
# Основной лог
tail -f /var/log/backup-system/backup.log

# Лог cron
tail -f /var/log/backup-system/cron.log

# Отчёты о бэкапах
ls /var/log/backup-system/backup_report_*.txt
```

### Уведомления

Настройте в конфигурации:

```bash
# Email
EMAIL_ENABLED=true
EMAIL_TO="admin@company.com"
SMTP_SERVER="smtp.company.com"

# Slack
SLACK_ENABLED=true
SLACK_WEBHOOK_URL="https://hooks.slack.com/services/..."

# Telegram
TELEGRAM_ENABLED=true
TELEGRAM_BOT_TOKEN="your-bot-token"
TELEGRAM_CHAT_ID="your-chat-id"
```

Тестирование уведомлений:
```bash
source /opt/backup-system/scripts/modules/alerts.sh
test_alerts
```

## 🔐 Безопасность

### Ключ шифрования

**ВАЖНО:** Сохраните ключ шифрования в надёжном месте!

```bash
# Резервная копия ключа
sudo cp /etc/backup-system/encryption.key /secure/backup/

# Ротация ключа
source /opt/backup-system/scripts/modules/encryption.sh
rotate_encryption_key
```

### Права доступа

```bash
# Права на ключ
sudo chmod 600 /etc/backup-system/encryption.key

# Права на директории
sudo chmod 700 /var/backups
```

## 🔄 Lifecycle Policies (S3)

| Действие | Дни |
|----------|-----|
| Переход в Standard-IA | 30 |
| Переход в Glacier | 90 |
| Удаление | 365 |
| Удаление версий | 90 |

## 🏗 Структура проекта

```
backup-system/
├── install.sh              # Скрипт установки
├── README.md               # Документация
├── config/
│   └── backup.conf         # Конфигурация
├── scripts/
│   ├── backup.sh           # Основной скрипт бэкапа
│   ├── restore.sh          # Скрипт восстановления
│   ├── setup_cron.sh       # Настройка расписания
│   └── modules/
│       ├── logging.sh      # Модуль логирования
│       ├── encryption.sh   # Модуль шифрования
│       ├── s3_upload.sh    # Модуль S3
│       ├── verification.sh # Модуль верификации
│       └── alerts.sh       # Модуль алертов
├── tools/
│   ├── verify_checksum.c   # C-утилита верификации
│   └── Makefile
└── aws/
    ├── iam-policy.json     # IAM политика
    └── lifecycle-policy.json # Lifecycle политика
```

## 🧪 Тестирование

```bash
# Тест шифрования
source /opt/backup-system/scripts/modules/encryption.sh
test_encryption_key

# Тестовый бэкап
backup-system --dry-run

# Тест утилиты верификации
cd /opt/backup-system/tools
make test
```

## 🐛 Устранение неполадок

### Ошибка "Encryption key not found"
```bash
# Проверьте существование ключа
ls -la /etc/backup-system/encryption.key

# Или сгенерируйте новый
openssl rand -base64 32 > /etc/backup-system/encryption.key
```

### Ошибка "S3 upload failed"
```bash
# Проверьте AWS credentials
aws sts get-caller-identity

# Проверьте доступ к bucket
aws s3 ls s3://your-bucket
```

### Ошибка "Insufficient disk space"
```bash
# Проверьте свободное место
df -h /var/backups

# Очистите старые бэкапы
find /var/backups -mtime +7 -delete
```

## 📝 Лицензия

MIT License

## 🤝 Поддержка

- Email: support@company.com
- Issues: https://github.com/your-repo/backup-system/issues
