# CloudPulse System Architecture

## 1. Network Isolation Model

CloudPulse enforces defense-in-depth at both the **AWS VPC** layer and the **Docker network** layer:

```mermaid
flowchart LR
    User["Internet Client"] -->|"HTTPS :443 / HTTP :80"| SG["AWS Security Group (80, 443, Admin SSH)"]
    SG --> Nginx["Nginx Edge Proxy (frontend_net + backend_net)"]

    subgraph DockerHost["EC2 Ubuntu Host (UFW + fail2ban + sysctl)"]
        Nginx -->|"/ -> Static UI"| UI["Dashboard Assets"]
        Nginx -->|"/api/* -> Upstream"| ActiveAPI["FastAPI Worker (api-blue or api-green)"]
        subgraph InternalNet["backend_net (internal: true - No Internet)"]
            ActiveAPI -->|"TCP 5432"| PG["PostgreSQL 16"]
            ActiveAPI -->|"TCP 6379"| Redis["Redis 7 Cache"]
        end
    end

    EC2Role["IAM Instance Profile"] -->|"AWS CLI (No Static Keys)"| S3["S3 Encrypted Backups"]
    EC2Role -->|"Alerts"| SNS["AWS SNS Topic"]
```

### Why Dual Docker Networks?
- **`frontend_net`** bridges external traffic to the **Nginx** container.
- **`backend_net`** is marked `internal: true`, meaning Docker prevents outbound internet access from `api-blue`, `api-green`, `postgres`, and `redis`, and exposes **zero** database ports to the host.
- **Nginx** is the single dual-homed bridge between the two networks.

---

## 2. Zero-Downtime Blue-Green Deployment Flow

`scripts/deploy.sh` eliminates request drops during code releases:

1. Acquires an exclusive lock (`flock`) so two deploys cannot race.
2. Reads `nginx/conf.d/upstream.conf` to detect the active slot (`blue` or `green`).
3. Pulls the latest `main` commit and builds the **inactive** slot tagged with the Git short SHA.
4. Polls `http://127.0.0.1:8000/api/ready` inside the new container (verifying both PostgreSQL and Redis connectivity).
5. Atomically updates `upstream.conf`, runs `nginx -t`, and executes `nginx -s reload` (existing connections finish cleanly; new connections route to the new slot).
6. Drains and stops the old container. If any step fails, the active container remains untouched.

---

## 3. Container & Linux Hardening Controls

| Layer | Control Implemented |
| :--- | :--- |
| **Linux Host** | Non-root `deploy` user, `PermitRootLogin no`, `PasswordAuthentication no`, `ufw`, `fail2ban`, `sysctl` SYN-cookie & reverse-path filtering |
| **Docker Daemon / Compose** | `no-new-privileges:true`, per-container CPU & memory limits, log rotation (`10m x 5`), explicit `HEALTHCHECK` probes |
| **Application Image** | Multi-stage `python:3.12-slim` build, runs as UID `10001` (`appuser`), `.dockerignore` excludes tests/secrets |
| **Nginx Reverse Proxy** | `server_tokens off`, rate limiting (`15r/s`, `burst=25`), security headers, JSON structured access logs, restricted `/nginx_status` |
| **AWS IAM** | EC2 Instance Profile for S3 & SNS access—no `AWS_ACCESS_KEY_ID` stored on disk |
