"""CloudPulse FastAPI application entrypoint."""

import json
import logging
import time
from datetime import datetime, timezone
from typing import Any

from fastapi import FastAPI, HTTPException, Response, status
from fastapi.responses import PlainTextResponse

from .config import settings
from .db import (
    cache_delete,
    cache_get_json,
    cache_set_json,
    check_postgres_health,
    check_redis_health,
    get_db_connection,
)
from .models import ServiceCreate, ServiceStatusPatch

CACHE_KEY_SERVICES = "cloudpulse:services:all"
START_TIME = time.time()
REQUEST_COUNT = 0


class JsonLogFormatter(logging.Formatter):
    """Emit logs as single-line JSON for CloudWatch / Docker log drivers."""

    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
            "service": settings.app_name,
            "color": settings.app_color,
            "hostname": settings.hostname,
        }
        return json.dumps(payload)


def configure_logging() -> None:
    """Configure root logger with structured JSON formatting."""
    handler = logging.StreamHandler()
    handler.setFormatter(JsonLogFormatter())
    root = logging.getLogger()
    root.handlers.clear()
    root.addHandler(handler)
    root.setLevel(getattr(logging, settings.log_level.upper(), logging.INFO))


configure_logging()
logger = logging.getLogger("cloudpulse.api")

app = FastAPI(
    title="CloudPulse DevOps API",
    version=settings.app_version,
    docs_url="/api/docs",
    openapi_url="/api/openapi.json",
)


@app.middleware("http")
async def request_metrics_middleware(request, call_next):
    """Attach response timing and deployment metadata headers to every response."""
    global REQUEST_COUNT
    REQUEST_COUNT += 1
    started = time.perf_counter()
    response = await call_next(request)
    elapsed_ms = round((time.perf_counter() - started) * 1000, 2)
    response.headers["X-Backend-Color"] = settings.app_color
    response.headers["X-Backend-Host"] = settings.hostname
    response.headers["X-Response-Time-Ms"] = str(elapsed_ms)
    return response


@app.get("/api/health")
def health() -> dict[str, Any]:
    """Liveness probe returning container identity for Blue-Green verification."""
    return {
        "status": "ok",
        "service": settings.app_name,
        "environment": settings.app_env,
        "version": settings.app_version,
        "color": settings.app_color,
        "hostname": settings.hostname,
        "uptime_seconds": round(time.time() - START_TIME, 1),
    }


@app.get("/api/ready")
def ready(response: Response) -> dict[str, Any]:
    """Readiness probe checking PostgreSQL and Redis dependencies."""
    pg = check_postgres_health()
    rd = check_redis_health()
    overall_ok = pg["status"] == "up" and rd["status"] == "up"
    if not overall_ok:
        response.status_code = status.HTTP_503_SERVICE_UNAVAILABLE
    return {
        "status": "ready" if overall_ok else "degraded",
        "color": settings.app_color,
        "hostname": settings.hostname,
        "dependencies": {
            "postgres": pg,
            "redis": rd,
        },
    }


@app.get("/api/services")
def list_services(response: Response) -> dict[str, Any]:
    """Return monitored services, backed by Redis read-through cache."""
    cached = cache_get_json(CACHE_KEY_SERVICES)
    if cached is not None:
        response.headers["X-Cache"] = "HIT"
        return {
            "source": "redis-cache",
            "color": settings.app_color,
            "hostname": settings.hostname,
            "services": cached,
        }

    try:
        with get_db_connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    SELECT id, name, endpoint, region, status, latency_ms,
                           created_at, updated_at
                    FROM services
                    ORDER BY id ASC;
                    """
                )
                rows = cur.fetchall()
    except Exception as exc:
        logger.error("Failed to list services: %s", exc)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Database unavailable",
        ) from exc

    cache_set_json(CACHE_KEY_SERVICES, rows, settings.cache_ttl_seconds)
    response.headers["X-Cache"] = "MISS"
    return {
        "source": "postgres",
        "color": settings.app_color,
        "hostname": settings.hostname,
        "services": rows,
    }


@app.post("/api/services", status_code=status.HTTP_201_CREATED)
def create_service(payload: ServiceCreate) -> dict[str, Any]:
    """Register a new monitored service in PostgreSQL and invalidate cache."""
    try:
        with get_db_connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO services (name, endpoint, region, status, latency_ms)
                    VALUES (%s, %s, %s, %s, %s)
                    RETURNING id, name, endpoint, region, status, latency_ms,
                              created_at, updated_at;
                    """,
                    (
                        payload.name,
                        payload.endpoint,
                        payload.region,
                        payload.status,
                        payload.latency_ms,
                    ),
                )
                row = cur.fetchone()
            conn.commit()
    except Exception as exc:
        logger.error("Failed to insert service: %s", exc)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to persist service",
        ) from exc

    cache_delete(CACHE_KEY_SERVICES)
    return {"service": row}


@app.patch("/api/services/{service_id}")
def update_service_status(service_id: int, payload: ServiceStatusPatch) -> dict[str, Any]:
    """Update status and optional latency of a monitored service."""
    try:
        with get_db_connection() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    UPDATE services
                    SET status = %s,
                        latency_ms = COALESCE(%s, latency_ms),
                        updated_at = NOW()
                    WHERE id = %s
                    RETURNING id, name, endpoint, region, status, latency_ms,
                              created_at, updated_at;
                    """,
                    (payload.status, payload.latency_ms, service_id),
                )
                row = cur.fetchone()
            conn.commit()
    except Exception as exc:
        logger.error("Failed to update service %s: %s", service_id, exc)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to update service",
        ) from exc

    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Service not found")

    cache_delete(CACHE_KEY_SERVICES)
    return {"service": row}


@app.delete("/api/services/{service_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_service(service_id: int) -> Response:
    """Remove a monitored service from the registry."""
    try:
        with get_db_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM services WHERE id = %s RETURNING id;", (service_id,))
                deleted = cur.fetchone()
            conn.commit()
    except Exception as exc:
        logger.error("Failed to delete service %s: %s", service_id, exc)
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to delete service",
        ) from exc

    if deleted is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Service not found")

    cache_delete(CACHE_KEY_SERVICES)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@app.get("/api/metrics", response_class=PlainTextResponse)
def metrics() -> str:
    """Expose lightweight Prometheus-compatible application metrics."""
    uptime = round(time.time() - START_TIME, 2)
    pg = check_postgres_health()
    rd = check_redis_health()
    lines = [
        "# HELP cloudpulse_requests_total Total HTTP requests handled by this worker.",
        "# TYPE cloudpulse_requests_total counter",
        f'cloudpulse_requests_total{{color="{settings.app_color}",host="{settings.hostname}"}} {REQUEST_COUNT}',
        "# HELP cloudpulse_uptime_seconds Process uptime in seconds.",
        "# TYPE cloudpulse_uptime_seconds gauge",
        f'cloudpulse_uptime_seconds{{color="{settings.app_color}",host="{settings.hostname}"}} {uptime}',
        "# HELP cloudpulse_dependency_up Dependency health (1 = up, 0 = down).",
        "# TYPE cloudpulse_dependency_up gauge",
        f'cloudpulse_dependency_up{{dependency="postgres"}} {1 if pg["status"] == "up" else 0}',
        f'cloudpulse_dependency_up{{dependency="redis"}} {1 if rd["status"] == "up" else 0}',
    ]
    return "\n".join(lines) + "\n"
