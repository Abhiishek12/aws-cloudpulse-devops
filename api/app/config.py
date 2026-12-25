"""Application configuration loaded from environment variables."""

import os
import socket
from dataclasses import dataclass


@dataclass(frozen=True)
class Settings:
    """Immutable runtime configuration for the CloudPulse API."""

    app_name: str = os.getenv("APP_NAME", "CloudPulse")
    app_env: str = os.getenv("APP_ENV", "production")
    app_version: str = os.getenv("APP_VERSION", "1.0.0")
    app_color: str = os.getenv("APP_COLOR", "blue")
    hostname: str = os.getenv("HOSTNAME", socket.gethostname())
    database_url: str = os.getenv(
        "DATABASE_URL",
        "postgresql://cloudpulse:cloudpulse@postgres:5432/cloudpulse",
    )
    redis_url: str = os.getenv("REDIS_URL", "redis://:cloudpulse@redis:6379/0")
    cache_ttl_seconds: int = int(os.getenv("CACHE_TTL_SECONDS", "15"))
    log_level: str = os.getenv("LOG_LEVEL", "INFO")


settings = Settings()
