"""Pydantic schemas for request validation and API responses."""

from datetime import datetime
from typing import Literal, Optional

from pydantic import BaseModel, Field

ServiceStatus = Literal["operational", "degraded", "outage", "maintenance"]


class ServiceCreate(BaseModel):
    """Payload to register or update a monitored service."""

    name: str = Field(..., min_length=2, max_length=80)
    endpoint: str = Field(..., min_length=3, max_length=255)
    region: str = Field(default="ap-south-1", min_length=2, max_length=40)
    status: ServiceStatus = Field(default="operational")
    latency_ms: int = Field(default=18, ge=0, le=60000)


class ServiceStatusPatch(BaseModel):
    """Payload to update an existing service's health status."""

    status: ServiceStatus
    latency_ms: Optional[int] = Field(default=None, ge=0, le=60000)


class ServiceOut(BaseModel):
    """Serialized representation of a monitored service."""

    id: int
    name: str
    endpoint: str
    region: str
    status: ServiceStatus
    latency_ms: int
    created_at: datetime
    updated_at: datetime
