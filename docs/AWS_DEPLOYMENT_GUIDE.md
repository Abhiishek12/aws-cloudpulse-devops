# AWS Production Deployment Guide

This guide walks through deploying **CloudPulse** on AWS using either the **AWS CLI script** or the **AWS Management Console** (Free Tier compatible with `t2.micro` / `t3.micro`).

---

## Step 1: Create S3 Bucket & IAM Role (Zero Static Credentials)

1. **Create an S3 Bucket** (e.g., `cloudpulse-prod-backups-<your-id>`):
   - Block all public access.
   - Enable Default Encryption (SSE-S3 / AES256).
   - Add a Lifecycle Rule to transition backups older than 30 days to Glacier or expire after 90 days.

2. **Create an IAM Role for EC2**:
   - Trusted entity: **AWS Service -> EC2**
   - Attach permissions for your backup bucket (`s3:PutObject`, `s3:ListBucket` on `arn:aws:s3:::cloudpulse-prod-backups-*`) and optionally `sns:Publish` for alerts.
   - Name the role `CloudPulseEC2Role`.

---

## Step 2: Provision Custom VPC & Security Group

Option A — Run the automated script from your local machine (with AWS CLI configured):
```bash
chmod +x scripts/aws-vpc-setup.sh
AWS_REGION=ap-south-1 ./scripts/aws-vpc-setup.sh
```

Option B — AWS Console:
- Create VPC `10.0.0.0/16` with DNS hostnames enabled.
- Create Public Subnet (`10.0.1.0/24`) + Internet Gateway + Route Table (`0.0.0.0/0 -> igw`).
- Create Security Group `cloudpulse-edge-sg`:
  - Inbound `TCP 80` from `0.0.0.0/0`
  - Inbound `TCP 443` from `0.0.0.0/0`
  - Inbound `TCP 22` from **My IP** only

---

## Step 3: Launch EC2 with Zero-Touch User Data

1. Choose **Ubuntu Server 24.04 LTS** (`t3.micro` or `t2.micro`).
2. Attach the `CloudPulseEC2Role` IAM Instance Profile.
3. Place it in your **Public Subnet** with `cloudpulse-edge-sg`.
4. Under **Advanced details -> User data**, paste:
   ```bash
   #!/bin/bash
   export REPO_URL="https://github.com/Abhiishek12/aws-cloudpulse-devops.git"
   curl -fsSL "https://raw.githubusercontent.com/Abhiishek12/aws-cloudpulse-devops/main/scripts/bootstrap-ec2.sh" -o /tmp/bootstrap.sh
   chmod +x /tmp/bootstrap.sh
   /tmp/bootstrap.sh
   ```
   *(Or SSH into the instance, clone your repo to `/opt/cloudpulse`, and run `sudo ./scripts/bootstrap-ec2.sh`.)*

---

## Step 4: Configure Environment & Cron Automation

SSH in as the hardened `deploy` user:
```bash
ssh -i your-key.pem deploy@<EC2_PUBLIC_IP>
cd /opt/cloudpulse
cp .env.example .env
nano .env   # Set strong POSTGRES_PASSWORD, REDIS_PASSWORD, and S3_BACKUP_BUCKET
```

Ensure scripts are executable and start the stack:
```bash
chmod +x scripts/*.sh
./scripts/deploy.sh deploy main
```

Install cron jobs (`crontab -e`):
```cron
# Health watchdog every 5 minutes
*/5 * * * * /opt/cloudpulse/scripts/health-watchdog.sh >> /var/log/cloudpulse-watchdog.log 2>&1

# Encrypted PostgreSQL + Nginx log backup to S3 daily at 02:15 UTC
15 2 * * * /opt/cloudpulse/scripts/backup-to-s3.sh >> /var/log/cloudpulse-backup.log 2>&1
```

---

## Step 5: Enable HTTPS with Let's Encrypt (Optional Domain)

1. Point an `A` record in Route 53 (or your DNS provider) to your EC2 Elastic IP.
2. Obtain a certificate with Certbot and switch `nginx/conf.d/default.conf` using `nginx/ssl/ssl.conf.template`.
3. Reload Nginx: `docker exec cloudpulse-nginx nginx -s reload`.
