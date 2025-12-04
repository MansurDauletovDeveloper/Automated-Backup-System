#!/bin/bash
# =============================================================================
# ALERTS MODULE
# Модуль уведомлений и алертов
# =============================================================================

# Зависит от: logging.sh

# Отправка email
send_email_alert() {
    local subject="$1"
    local message="$2"
    local priority="${3:-normal}"  # high, normal, low
    
    if [[ "$EMAIL_ENABLED" != "true" ]]; then
        log_debug "Email alerts disabled"
        return 0
    fi
    
    log_debug "Sending email alert: $subject"
    
    local mail_priority=""
    case $priority in
        high) mail_priority="X-Priority: 1\nImportance: high" ;;
        low) mail_priority="X-Priority: 5\nImportance: low" ;;
        *) mail_priority="X-Priority: 3\nImportance: normal" ;;
    esac
    
    # Форматирование HTML письма
    local html_message=$(cat << EOF
<!DOCTYPE html>
<html>
<head>
    <style>
        body { font-family: Arial, sans-serif; margin: 20px; }
        .header { background-color: #2c3e50; color: white; padding: 15px; border-radius: 5px 5px 0 0; }
        .content { background-color: #f9f9f9; padding: 15px; border: 1px solid #ddd; }
        .success { border-left: 4px solid #27ae60; }
        .error { border-left: 4px solid #e74c3c; }
        .warning { border-left: 4px solid #f39c12; }
        .footer { background-color: #ecf0f1; padding: 10px; font-size: 12px; color: #7f8c8d; }
        pre { background-color: #eee; padding: 10px; overflow-x: auto; }
    </style>
</head>
<body>
    <div class="header">
        <h2>Backup System Alert</h2>
    </div>
    <div class="content">
        <h3>$subject</h3>
        <pre>$(echo -e "$message")</pre>
    </div>
    <div class="footer">
        <p>Sent by Automated Backup System at $(date '+%Y-%m-%d %H:%M:%S')</p>
        <p>Server: $(hostname)</p>
    </div>
</body>
</html>
EOF
)
    
    # Отправка через различные методы
    if command -v sendmail &> /dev/null; then
        send_via_sendmail "$subject" "$html_message"
    elif command -v mail &> /dev/null; then
        send_via_mail "$subject" "$message"
    elif command -v curl &> /dev/null && [[ -n "$SMTP_SERVER" ]]; then
        send_via_smtp "$subject" "$html_message"
    else
        log_warn "No email sending method available"
        return 1
    fi
}

send_via_sendmail() {
    local subject="$1"
    local body="$2"
    
    {
        echo "From: $EMAIL_FROM"
        echo "To: $EMAIL_TO"
        echo "Subject: $subject"
        echo "MIME-Version: 1.0"
        echo "Content-Type: text/html; charset=utf-8"
        echo ""
        echo "$body"
    } | sendmail -t
    
    return $?
}

send_via_mail() {
    local subject="$1"
    local body="$2"
    
    echo -e "$body" | mail -s "$subject" "$EMAIL_TO"
    return $?
}

send_via_smtp() {
    local subject="$1"
    local body="$2"
    
    local smtp_password="${SMTP_PASSWORD:-}"
    
    if [[ -z "$smtp_password" ]]; then
        log_error "SMTP_PASSWORD not set"
        return 1
    fi
    
    curl --silent --ssl-reqd \
        --url "smtps://${SMTP_SERVER}:${SMTP_PORT}" \
        --user "${SMTP_USER}:${smtp_password}" \
        --mail-from "$EMAIL_FROM" \
        --mail-rcpt "$EMAIL_TO" \
        --upload-file - << EOF
From: $EMAIL_FROM
To: $EMAIL_TO
Subject: $subject
MIME-Version: 1.0
Content-Type: text/html; charset=utf-8

$body
EOF
    
    return $?
}

# Отправка в Slack
send_slack_alert() {
    local title="$1"
    local message="$2"
    local color="${3:-}"
    
    if [[ "$SLACK_ENABLED" != "true" ]]; then
        log_debug "Slack alerts disabled"
        return 0
    fi
    
    local webhook_url="${SLACK_WEBHOOK_URL:-}"
    
    if [[ -z "$webhook_url" ]]; then
        log_error "SLACK_WEBHOOK_URL not set"
        return 1
    fi
    
    log_debug "Sending Slack alert: $title"
    
    # Определение цвета на основе статуса
    if [[ -z "$color" ]]; then
        if [[ "$title" == *"SUCCESS"* ]]; then
            color="good"
        elif [[ "$title" == *"FAILED"* ]] || [[ "$title" == *"ERROR"* ]]; then
            color="danger"
        else
            color="warning"
        fi
    fi
    
    local payload=$(cat << EOF
{
    "channel": "$SLACK_CHANNEL",
    "username": "Backup System",
    "icon_emoji": ":floppy_disk:",
    "attachments": [
        {
            "color": "$color",
            "title": "$title",
            "text": "$(echo -e "$message" | sed 's/"/\\"/g' | tr '\n' ' ')",
            "fields": [
                {
                    "title": "Server",
                    "value": "$(hostname)",
                    "short": true
                },
                {
                    "title": "Time",
                    "value": "$(date '+%Y-%m-%d %H:%M:%S')",
                    "short": true
                }
            ],
            "footer": "Automated Backup System",
            "ts": $(date +%s)
        }
    ]
}
EOF
)
    
    curl -s -X POST -H 'Content-type: application/json' \
        --data "$payload" \
        "$webhook_url" > /dev/null
    
    return $?
}

# Отправка в Telegram
send_telegram_alert() {
    local title="$1"
    local message="$2"
    
    if [[ "$TELEGRAM_ENABLED" != "true" ]]; then
        log_debug "Telegram alerts disabled"
        return 0
    fi
    
    local bot_token="${TELEGRAM_BOT_TOKEN:-}"
    local chat_id="${TELEGRAM_CHAT_ID:-}"
    
    if [[ -z "$bot_token" ]] || [[ -z "$chat_id" ]]; then
        log_error "Telegram bot token or chat ID not set"
        return 1
    fi
    
    log_debug "Sending Telegram alert: $title"
    
    # Определение эмодзи
    local emoji="📋"
    if [[ "$title" == *"SUCCESS"* ]]; then
        emoji="✅"
    elif [[ "$title" == *"FAILED"* ]] || [[ "$title" == *"ERROR"* ]]; then
        emoji="❌"
    elif [[ "$title" == *"WARNING"* ]]; then
        emoji="⚠️"
    fi
    
    local text="$emoji <b>$title</b>

<pre>$(echo -e "$message")</pre>

🖥 Server: <code>$(hostname)</code>
🕐 Time: $(date '+%Y-%m-%d %H:%M:%S')"
    
    curl -s -X POST "https://api.telegram.org/bot${bot_token}/sendMessage" \
        -d chat_id="$chat_id" \
        -d text="$text" \
        -d parse_mode="HTML" > /dev/null
    
    return $?
}

# Отправка в PagerDuty (для критических алертов)
send_pagerduty_alert() {
    local title="$1"
    local message="$2"
    local severity="${3:-error}"  # critical, error, warning, info
    
    local routing_key="${PAGERDUTY_ROUTING_KEY:-}"
    
    if [[ -z "$routing_key" ]]; then
        log_debug "PagerDuty not configured"
        return 0
    fi
    
    log_debug "Sending PagerDuty alert: $title"
    
    local payload=$(cat << EOF
{
    "routing_key": "$routing_key",
    "event_action": "trigger",
    "dedup_key": "backup-$(hostname)-$(date +%Y%m%d)",
    "payload": {
        "summary": "$title",
        "severity": "$severity",
        "source": "$(hostname)",
        "custom_details": {
            "message": "$(echo -e "$message" | sed 's/"/\\"/g')",
            "timestamp": "$(date -Iseconds)"
        }
    }
}
EOF
)
    
    curl -s -X POST "https://events.pagerduty.com/v2/enqueue" \
        -H "Content-Type: application/json" \
        -d "$payload" > /dev/null
    
    return $?
}

# Логирование в syslog
send_syslog_alert() {
    local title="$1"
    local message="$2"
    local priority="${3:-user.notice}"
    
    if command -v logger &> /dev/null; then
        logger -p "$priority" -t "backup-system" "$title: $message"
    fi
}

# Универсальная функция отправки алертов
send_alert() {
    local severity="$1"  # critical, error, warning, info
    local title="$2"
    local message="$3"
    
    log_info "Sending alert [$severity]: $title"
    
    # Всегда логируем в syslog
    local syslog_priority="user.notice"
    case $severity in
        critical) syslog_priority="user.crit" ;;
        error) syslog_priority="user.err" ;;
        warning) syslog_priority="user.warning" ;;
    esac
    send_syslog_alert "$title" "$message" "$syslog_priority"
    
    # Отправка по всем настроенным каналам
    local errors=0
    
    if [[ "$EMAIL_ENABLED" == "true" ]]; then
        send_email_alert "$title" "$message" || ((errors++))
    fi
    
    if [[ "$SLACK_ENABLED" == "true" ]]; then
        send_slack_alert "$title" "$message" || ((errors++))
    fi
    
    if [[ "$TELEGRAM_ENABLED" == "true" ]]; then
        send_telegram_alert "$title" "$message" || ((errors++))
    fi
    
    # PagerDuty только для критических
    if [[ "$severity" == "critical" ]]; then
        send_pagerduty_alert "$title" "$message" "$severity" || ((errors++))
    fi
    
    if [[ $errors -gt 0 ]]; then
        log_warn "Some alerts failed to send ($errors failures)"
        return 1
    fi
    
    return 0
}

# Тестирование уведомлений
test_alerts() {
    local test_title="Backup System Test Alert"
    local test_message="This is a test message to verify alert configuration.\n\nTimestamp: $(date)\nServer: $(hostname)"
    
    log_info "Testing alert configuration..."
    
    echo "Testing Email..."
    if [[ "$EMAIL_ENABLED" == "true" ]]; then
        send_email_alert "$test_title" "$test_message" && echo "Email: OK" || echo "Email: FAILED"
    else
        echo "Email: DISABLED"
    fi
    
    echo "Testing Slack..."
    if [[ "$SLACK_ENABLED" == "true" ]]; then
        send_slack_alert "$test_title" "$test_message" && echo "Slack: OK" || echo "Slack: FAILED"
    else
        echo "Slack: DISABLED"
    fi
    
    echo "Testing Telegram..."
    if [[ "$TELEGRAM_ENABLED" == "true" ]]; then
        send_telegram_alert "$test_title" "$test_message" && echo "Telegram: OK" || echo "Telegram: FAILED"
    else
        echo "Telegram: DISABLED"
    fi
    
    log_info "Alert testing complete"
}
