#!/usr/bin/env bash
# ==============================================================================
# CloudPulse Host, Network & Container Health Watchdog
# Cron example (every 5 minutes):
#   */5 * * * * /opt/cloudpulse/scripts/health-watchdog.sh >> /var/log/cloudpulse-watchdog.log 2>&1
# ==============================================================================
set -euo pipefail

APP_URL="${APP_URL:-http://127.0.0.1/api/ready}"
NGINX_URL="${NGINX_URL:-http://127.0.0.1/healthz}"
DISK_THRESHOLD="${DISK_THRESHOLD:-85}"
MEM_THRESHOLD="${MEM_THRESHOLD:-90}"
SNS_TOPIC_ARN="${SNS_TOPIC_ARN:-}"
AWS_REGION="${AWS_REGION:-ap-south-1}"

ALERTS=()

log() {
    printf '[%s] [WATCHDOG] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

add_alert() {
    ALERTS+=("$1")
    log "ALERT: $1"
}

check_disk() {
    local usage
    usage="$(df -P / | awk 'NR==2 {gsub("%", "", $5); print $5}')"
    if (( usage >= DISK_THRESHOLD )); then
        add_alert "Root disk usage is critical: ${usage}% (threshold ${DISK_THRESHOLD}%)"
    fi
}

check_memory() {
    local mem_pct
    mem_pct="$(free | awk '/^Mem:/ {printf "%.0f", ($3/$2)*100}')"
    if (( mem_pct >= MEM_THRESHOLD )); then
        add_alert "Memory usage is high: ${mem_pct}% (threshold ${MEM_THRESHOLD}%)"
    fi
}

check_http() {
    local name="$1"
    local url="$2"
    local code
    code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 "${url}" || echo '000')"
    if [[ "${code}" != "200" ]]; then
        add_alert "${name} endpoint ${url} returned HTTP ${code}"
    fi
}

check_unhealthy_containers() {
    local unhealthy
    unhealthy="$(docker ps --filter 'health=unhealthy' --format '{{.Names}}' || true)"
    if [[ -n "${unhealthy}" ]]; then
        add_alert "Unhealthy containers detected: ${unhealthy}"
    fi
}

send_alerts() {
    if (( ${#ALERTS[@]} == 0 )); then
        log "All checks green (disk, memory, containers, HTTP ingress)."
        return
    fi

    local summary
    summary="$(printf 'Host: %s\nTime: %s\n\nIssues:\n' "$(hostname)" "$(date -u +'%Y-%m-%dT%H:%M:%SZ')")"
    for item in "${ALERTS[@]}"; do
        summary+="- ${item}"$'\n'
    done

    if [[ -n "${SNS_TOPIC_ARN}" ]] && command -v aws >/dev/null 2>&1; then
        aws sns publish \
            --region "${AWS_REGION}" \
            --topic-arn "${SNS_TOPIC_ARN}" \
            --subject "CloudPulse Watchdog Alert on $(hostname)" \
            --message "${summary}" >/dev/null || true
    fi
    exit 1
}

main() {
    check_disk
    check_memory
    check_unhealthy_containers
    check_http "Nginx Edge" "${NGINX_URL}"
    check_http "API Readiness" "${APP_URL}"
    send_alerts
}

main "$@"
