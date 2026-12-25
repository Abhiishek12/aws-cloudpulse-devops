-- CloudPulse Database Initialization Script
-- Executed automatically on first PostgreSQL container boot

CREATE TABLE IF NOT EXISTS services (
    id SERIAL PRIMARY KEY,
    name VARCHAR(80) NOT NULL UNIQUE,
    endpoint VARCHAR(255) NOT NULL,
    region VARCHAR(40) NOT NULL DEFAULT 'ap-south-1',
    status VARCHAR(20) NOT NULL DEFAULT 'operational',
    latency_ms INTEGER NOT NULL DEFAULT 15,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO services (name, endpoint, region, status, latency_ms)
VALUES
    ('Nginx Edge Gateway', 'https://edge.cloudpulse.internal/healthz', 'ap-south-1', 'operational', 4),
    ('Core Telemetry API', 'http://api.internal:8000/api/health', 'ap-south-1', 'operational', 12),
    ('PostgreSQL Primary', 'postgres.backend_net:5432', 'ap-south-1', 'operational', 6),
    ('Redis Read Cache', 'redis.backend_net:6379', 'ap-south-1', 'operational', 2),
    ('S3 Log Archiver', 's3://cloudpulse-prod-backups/logs/', 'ap-south-1', 'operational', 41)
ON CONFLICT (name) DO NOTHING;
