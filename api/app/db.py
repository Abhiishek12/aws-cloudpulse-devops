"""PostgreSQL and Redis connection helpers with timing and graceful error handling."""

import json
import logging
import time
from contextlib import contextmanager
from typing import Any, Iterator, Optional

import psycopg
from psycopg.rows import dict_row
import redis

from .config import settings

logger = logging.getLogger("cloudpulse.db")

_redis_client: Optional[redis.Redis] = None


def get_redis_client() -> redis.Redis:
    """Return a lazily initialized Redis client."""
    global _redis_client
    if _redis_client is None:
        _redis_client = redis.from_url(
            settings.redis_url,
            decode_responses=True,
            socket_connect_timeout=2,
            socket_timeout=2,
        )
    return _redis_client


@contextmanager
def get_db_connection() -> Iterator[psycopg.Connection]:
    """Yield a PostgreSQL connection configured with dict rows."""
    conn = psycopg.connect(
        settings.database_url,
        row_factory=dict_row,
        connect_timeout=3,
    )
    try:
        yield conn
    finally:
        conn.close()


def check_postgres_health() -> dict[str, Any]:
    """Verify PostgreSQL connectivity and measure query latency."""
    start = time.perf_counter()
    try:
        with get_db_connection() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT 1 AS ok;")
                cur.fetchone()
        latency_ms = round((time.perf_counter() - start) * 1000, 2)
        return {"status": "up", "latency_ms": latency_ms}
    except Exception as exc:
        logger.warning("PostgreSQL health check failed: %s", exc)
        return {"status": "down", "error": str(exc)}


def check_redis_health() -> dict[str, Any]:
    """Verify Redis connectivity and measure ping latency."""
    start = time.perf_counter()
    try:
        client = get_redis_client()
        client.ping()
        latency_ms = round((time.perf_counter() - start) * 1000, 2)
        return {"status": "up", "latency_ms": latency_ms}
    except Exception as exc:
        logger.warning("Redis health check failed: %s", exc)
        return {"status": "down", "error": str(exc)}


def cache_get_json(key: str) -> Optional[Any]:
    """Fetch and deserialize a cached JSON value; return None on miss or error."""
    try:
        raw = get_redis_client().get(key)
        return json.loads(raw) if raw else None
    except Exception as exc:
        logger.debug("Redis GET skipped for %s: %s", key, exc)
        return None


def cache_set_json(key: str, value: Any, ttl_seconds: int) -> None:
    """Serialize and store a JSON value in Redis with TTL."""
    try:
        get_redis_client().setex(key, ttl_seconds, json.dumps(value, default=str))
    except Exception as exc:
        logger.debug("Redis SET skipped for %s: %s", key, exc)


def cache_delete(key: str) -> None:
    """Invalidate a cached key."""
    try:
        get_redis_client().delete(key)
    except Exception as exc:
        logger.debug("Redis DEL skipped for %s: %s", key, exc)
