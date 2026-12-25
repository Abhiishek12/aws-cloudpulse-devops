# CloudPulse — Production Multi-Container Web App on AWS

[![CloudPulse CI](https://img.shields.io/badge/CI-GitHub%20Actions-2088FF?logo=github-actions&logoColor=white)](.github/workflows/ci.yml)
[![Docker](https://img.shields.io/badge/Docker-Multi--Stage%20%26%20Isolated-2496ED?logo=docker&logoColor=white)](docker-compose.yml)
[![Nginx](https://img.shields.io/badge/Edge-Nginx%20Reverse%20Proxy-009639?logo=nginx&logoColor=white)](nginx/nginx.conf)
[![AWS](https://img.shields.io/badge/Cloud-AWS%20VPC%20%7C%20EC2%20%7C%20S3-FF9900?logo=amazonaws&logoColor=white)](docs/AWS_DEPLOYMENT_GUIDE.md)

**CloudPulse** is a production-grade, multi-tier DevOps reference platform built to demonstrate real-world **Linux hardening, TCP/IP & VPC networking, Docker container isolation, Nginx reverse proxying, Bash automation, and AWS cloud operations**.

It serves a live **Service Telemetry & Registry Dashboard** backed by FastAPI, PostgreSQL 16, and Redis 7 behind an Nginx reverse proxy—complete with **zero-downtime Blue-Green deployments**, **automated S3 backups**, and a **cron health watchdog**.

---

## Architecture Overview

```mermaid
flowchart TB
    Client["Browser / API Client"] -->|":80 / :443"| AWS["AWS Custom VPC + Edge Security Group"]
    AWS --> Nginx["Nginx 1.27 Reverse Proxy\n(Rate Limiting, Security Headers, JSON Logs)"]

    subgraph FrontendNet["frontend_net (Bridge)"]
        Nginx
    end

    subgraph BackendNet["backend_net (internal: true — No Public Internet)"]
        Nginx -->|"/api/* (upstream.conf)"| Blue["FastAPI Blue (UID 10001)"]
        Nginx -.->|"Zero-Downtime Switch"| Green["FastAPI Green (Standby)"]
        Blue --> PG["PostgreSQL 16"]
        Blue --> Redis["Redis 7 Cache"]
    end

    HostCron["Linux Cron + Bash Automation"] -->|"pg_dump + nginx logs"| S3["AWS S3 (IAM Role, SSE-AES256)"]
    HostCron -->|"Threshold / HTTP Alerts"| SNS["AWS SNS"]
```

---

## Key Engineering Highlights

| Domain | Implementation |
| :--- | :--- |
| **Docker & Containers** | Multi-stage Python 3.12 `Dockerfile`, non-root UID `10001`, `.dockerignore`, resource caps (`mem_limit`, `cpus`), `no-new-privileges:true`, log rotation |
| **Container Networking** | Dual-network isolation: `frontend_net` for ingress and `backend_net` (`internal: true`) so Postgres & Redis have **zero host ports** and **no internet access** |
| **Nginx Reverse Proxy** | Dynamic `upstream.conf` for Blue-Green reloads, `limit_req_zone` rate limiting, Gzip, security headers, JSON structured logs, `/healthz`, `/nginx_status`, TLS 1.3 template |
| **Bash Automation** | `deploy.sh` (Blue-Green + `flock` + health retries + rollback), `bootstrap-ec2.sh` (OS hardening + swap + Docker), `backup-to-s3.sh`, `health-watchdog.sh` |
| **AWS Infrastructure** | Custom VPC provisioner (`aws-vpc-setup.sh`), Security Group least-privilege rules, IAM Instance Profile (no static AWS keys), S3 encrypted backups, SNS alerts |
| **CI/CD & Testing** | GitHub Actions pipeline running `pytest` unit tests, `shellcheck` on all Bash scripts, `docker compose config`, and multi-stage image builds |

---

## Project Structure

```text
aws-cloudpulse-devops/
├── .github/workflows/ci.yml   # Automated pytest, ShellCheck & Docker build CI
├── api/                       # FastAPI telemetry service + unit tests + multi-stage Dockerfile
├── frontend/                  # Responsive dark-mode CloudPulse status dashboard
├── nginx/                     # Production Nginx reverse proxy, Blue-Green upstream & TLS template
├── postgres/init.sql          # Initial schema & seed telemetry records
├── scripts/
│   ├── bootstrap-ec2.sh       # Zero-touch EC2 Ubuntu hardening & Docker installer
│   ├── deploy.sh              # Blue-Green zero-downtime deploy, status & rollback CLI
│   ├── backup-to-s3.sh        # Compressed Postgres + Nginx log backup to AWS S3
│   ├── health-watchdog.sh     # Disk, RAM, container & HTTP readiness cron monitor
│   └── aws-vpc-setup.sh       # AWS CLI script for custom VPC, subnets & Security Groups
├── docs/
│   ├── ARCHITECTURE.md        # Deep-dive on network isolation & Blue-Green mechanics
│   └── AWS_DEPLOYMENT_GUIDE.md# Step-by-step AWS Console + CLI deployment guide
├── docker-compose.yml         # Dual-network production stack with Blue/Green profiles
├── Makefile                   # Shortcuts for build, test, lint, deploy & backup
└── .env.example               # Environment configuration template
```

---

## Quick Start (Local Docker)

```bash
# 1. Clone and configure environment
git clone https://github.com/Abhiishek12/aws-cloudpulse-devops.git
cd aws-cloudpulse-devops
cp .env.example .env

# 2. Build and start the stack
docker compose up -d --build

# 3. Verify endpoints
curl -i http://localhost/healthz
curl -s http://localhost/api/ready | jq
```

Open **`http://localhost`** in your browser to view the **CloudPulse Dashboard** (shows active `BLUE`/`GREEN` slot, container hostname, Redis `HIT`/`MISS` cache header, and Postgres latency).

---

## Zero-Downtime Blue-Green Deployment Demo

Watch Nginx shift traffic between `api-blue` and `api-green` without dropping a single request:

```bash
# Check active slot
./scripts/deploy.sh status

# Deploy update to inactive slot (builds, health-checks, reloads Nginx, drains old slot)
./scripts/deploy.sh deploy main

# Instant rollback if needed
./scripts/deploy.sh rollback
```

Verify the active slot switch via headers:
```bash
curl -I http://localhost/api/health
# Look for: X-Backend-Color: green (or blue)
```

---

## Running Unit Tests & Linting

```bash
# Backend unit tests
cd api
pip install -r requirements.txt -r requirements-dev.txt
pytest -v

# Bash script static analysis
shellcheck scripts/*.sh
```

---

## AWS Production Deployment

See [docs/AWS_DEPLOYMENT_GUIDE.md](docs/AWS_DEPLOYMENT_GUIDE.md) for the complete walkthrough covering:
- Creating an IAM Role (`CloudPulseEC2Role`) with zero hardcoded keys
- Provisioning a custom VPC (`10.0.0.0/16`) with `scripts/aws-vpc-setup.sh`
- Bootstrapping & hardening Ubuntu EC2 with `scripts/bootstrap-ec2.sh`
- Scheduling `health-watchdog.sh` and `backup-to-s3.sh` via `cron`

---

## Linux & Docker Troubleshooting Cheatsheet

```bash
# Inspect listening sockets on the host
ss -tulnp

# Inspect Nginx reverse proxy config & error logs
docker exec cloudpulse-nginx nginx -t
docker logs --tail 50 cloudpulse-nginx

# Verify internal network isolation (should NOT reach public internet from postgres)
docker exec cloudpulse-postgres ping -c 2 8.8.8.8

# Check container resource usage
docker stats --no-stream
```
