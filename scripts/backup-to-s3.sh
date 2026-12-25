#!/usr/bin/env bash
# ==============================================================================
# CloudPulse Automated PostgreSQL + Nginx Log Backup to AWS S3
# Uses EC2 IAM Instance Profile credentials (no hardcoded AWS keys).
# Cron example (daily at 02:15 UTC):
#   15 2 * * * /opt/cloudpulse/scripts/backup-to-s3.sh >> /var/log/cloudpulse-backup.log 2>&1
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -f "${PROJECT_ROOT}/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "${PROJECT_ROOT}/.env"
    set +a
fi

BACKUP_DIR="${BACKUP_DIR:-/var/backups/cloudpulse}"
RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
S3_BUCKET="${S3_BACKUP_BUCKET:-}"
AWS_REGION="${AWS_REGION:-ap-south-1}"
SNS_TOPIC_ARN="${SNS_TOPIC_ARN:-}"

POSTGRES_CONTAINER="${POSTGRES_CONTAINER:-cloudpulse-postgres}"
POSTGRES_USER="${POSTGRES_USER:-cloudpulse}"
POSTGRES_DB="${POSTGRES_DB:-cloudpulse}"

TIMESTAMP="$(date -u +'%Y%m%dT%H%M%SZ')"
DATE_PREFIX="$(date -u +'%Y/%m/%d')"

log() {
    printf '[%s] [BACKUP] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

notify_sns() {
    local subject="$1"
    local message="$2"
    if [[ -n "${SNS_TOPIC_ARN}" ]] && command -v aws >/dev/null 2>&1; then
        aws sns publish \
            --region "${AWS_REGION}" \
            --topic-arn "${SNS_TOPIC_ARN}" \
            --subject "${subject}" \
            --message "${message}" >/dev/null || true
    fi
}

cleanup_on_error() {
    notify_sns "CloudPulse Backup FAILED" "Backup failed on host $(hostname) at ${TIMESTAMP}."
}
trap cleanup_on_error ERR

main() {
    mkdir -p "${BACKUP_DIR}"

    local db_dump="${BACKUP_DIR}/postgres_${POSTGRES_DB}_${TIMESTAMP}.sql.gz"
    local logs_archive="${BACKUP_DIR}/nginx_logs_${TIMESTAMP}.tar.gz"

    log "Dumping PostgreSQL database '${POSTGRES_DB}'..."
    docker exec "${POSTGRES_CONTAINER}" \
        pg_dump -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" --clean --if-exists \
        | gzip -9 > "${db_dump}"

    sha256sum "${db_dump}" > "${db_dump}.sha256"
    log "Database dump created: ${db_dump} ($(du -h "${db_dump}" | cut -f1))"

    log "Archiving Nginx access and error logs..."
    docker exec cloudpulse-nginx sh -c "tar -czf - -C /var/log/nginx ." > "${logs_archive}" || true

    if [[ -n "${S3_BUCKET}" ]]; then
        command -v aws >/dev/null 2>&1 || { log "ERROR: aws CLI not installed"; exit 1; }
        local s3_path="s3://${S3_BUCKET}/cloudpulse/${DATE_PREFIX}"
        log "Uploading archives to ${s3_path} with AES256 server-side encryption..."
        aws s3 cp "${db_dump}" "${s3_path}/" --region "${AWS_REGION}" --sse AES256
        aws s3 cp "${db_dump}.sha256" "${s3_path}/" --region "${AWS_REGION}" --sse AES256
        if [[ -s "${logs_archive}" ]]; then
            aws s3 cp "${logs_archive}" "${s3_path}/" --region "${AWS_REGION}" --sse AES256
        fi
        log "S3 upload completed successfully."
    else
        log "S3_BACKUP_BUCKET is unset; keeping local backup only."
    fi

    log "Pruning local backups older than ${RETENTION_DAYS} days..."
    find "${BACKUP_DIR}" -type f -mtime +"${RETENTION_DAYS}" -delete

    log "Backup workflow finished cleanly."
}

main "$@"
