"""Unit tests for the CloudPulse FastAPI application."""

from datetime import datetime, timezone
from unittest.mock import MagicMock, patch

from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_health_endpoint_returns_identity_headers():
    """Liveness check returns 200 OK with Blue/Green identity metadata."""
    res = client.get("/api/health")
    assert res.status_code == 200
    body = res.json()
    assert body["status"] == "ok"
    assert body["service"] == "CloudPulse"
    assert "color" in body
    assert "X-Backend-Color" in res.headers
    assert "X-Response-Time-Ms" in res.headers


def test_ready_returns_503_when_dependency_down():
    """Readiness probe fails closed with 503 if PostgreSQL or Redis is unreachable."""
    with (
        patch("app.main.check_postgres_health", return_value={"status": "down", "error": "timeout"}),
        patch("app.main.check_redis_health", return_value={"status": "up", "latency_ms": 1.2}),
    ):
        res = client.get("/api/ready")

    assert res.status_code == 503
    assert res.json()["status"] == "degraded"


def test_ready_returns_200_when_dependencies_healthy():
    """Readiness probe returns 200 when both PostgreSQL and Redis report up."""
    with (
        patch("app.main.check_postgres_health", return_value={"status": "up", "latency_ms": 3.1}),
        patch("app.main.check_redis_health", return_value={"status": "up", "latency_ms": 0.9}),
    ):
        res = client.get("/api/ready")

    assert res.status_code == 200
    assert res.json()["status"] == "ready"


def test_list_services_cache_hit():
    """Cached response returns X-Cache: HIT without querying PostgreSQL."""
    sample = [
        {
            "id": 1,
            "name": "Nginx Edge",
            "endpoint": "http://localhost/healthz",
            "region": "ap-south-1",
            "status": "operational",
            "latency_ms": 4,
            "created_at": datetime.now(timezone.utc).isoformat(),
            "updated_at": datetime.now(timezone.utc).isoformat(),
        }
    ]
    with patch("app.main.cache_get_json", return_value=sample):
        res = client.get("/api/services")

    assert res.status_code == 200
    assert res.headers["X-Cache"] == "HIT"
    assert res.json()["source"] == "redis-cache"
    assert len(res.json()["services"]) == 1


def test_list_services_cache_miss_queries_postgres():
    """Cache miss queries PostgreSQL and populates Redis cache."""
    sample_rows = [
        {
            "id": 1,
            "name": "Core API",
            "endpoint": "http://api:8000/api/health",
            "region": "ap-south-1",
            "status": "operational",
            "latency_ms": 9,
            "created_at": datetime.now(timezone.utc),
            "updated_at": datetime.now(timezone.utc),
        }
    ]
    mock_cursor = MagicMock()
    mock_cursor.fetchall.return_value = sample_rows
    mock_conn = MagicMock()
    mock_conn.cursor.return_value.__enter__.return_value = mock_cursor
    mock_cm = MagicMock()
    mock_cm.__enter__.return_value = mock_conn

    with (
        patch("app.main.cache_get_json", return_value=None),
        patch("app.main.get_db_connection", return_value=mock_cm),
        patch("app.main.cache_set_json") as mock_cache_set,
    ):
        res = client.get("/api/services")

    assert res.status_code == 200
    assert res.headers["X-Cache"] == "MISS"
    assert res.json()["source"] == "postgres"
    mock_cache_set.assert_called_once()


def test_metrics_endpoint_exposes_prometheus_format():
    """Metrics endpoint exposes Prometheus gauge and counter lines."""
    with (
        patch("app.main.check_postgres_health", return_value={"status": "up", "latency_ms": 2.0}),
        patch("app.main.check_redis_health", return_value={"status": "up", "latency_ms": 1.0}),
    ):
        res = client.get("/api/metrics")

    assert res.status_code == 200
    assert "cloudpulse_requests_total" in res.text
    assert 'cloudpulse_dependency_up{dependency="postgres"} 1' in res.text
