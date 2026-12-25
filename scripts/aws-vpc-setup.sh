#!/usr/bin/env bash
# ==============================================================================
# CloudPulse AWS Custom VPC, Subnet & Security Group Provisioner (AWS CLI)
# Creates an isolated VPC (10.0.0.0/16) with Public + Private Subnets, IGW,
# Route Tables, and least-privilege Security Groups.
# ==============================================================================
set -euo pipefail

AWS_REGION="${AWS_REGION:-ap-south-1}"
PROJECT_TAG="${PROJECT_TAG:-cloudpulse-prod}"
VPC_CIDR="${VPC_CIDR:-10.0.0.0/16}"
PUBLIC_SUBNET_CIDR="${PUBLIC_SUBNET_CIDR:-10.0.1.0/24}"
PRIVATE_SUBNET_CIDR="${PRIVATE_SUBNET_CIDR:-10.0.2.0/24}"
MY_IP_CIDR="${MY_IP_CIDR:-$(curl -fsS https://checkip.amazonaws.com)/32}"

log() {
    printf '[%s] [AWS-VPC] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"
}

main() {
    log "Provisioning VPC in ${AWS_REGION} (SSH restricted to ${MY_IP_CIDR})..."

    local vpc_id
    vpc_id="$(aws ec2 create-vpc --region "${AWS_REGION}" --cidr-block "${VPC_CIDR}" \
        --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${PROJECT_TAG}-vpc}]" \
        --query 'Vpc.VpcId' --output text)"
    aws ec2 modify-vpc-attribute --region "${AWS_REGION}" --vpc-id "${vpc_id}" --enable-dns-hostnames
    log "Created VPC: ${vpc_id}"

    local igw_id
    igw_id="$(aws ec2 create-internet-gateway --region "${AWS_REGION}" \
        --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=${PROJECT_TAG}-igw}]" \
        --query 'InternetGateway.InternetGatewayId' --output text)"
    aws ec2 attach-internet-gateway --region "${AWS_REGION}" --vpc-id "${vpc_id}" --internet-gateway-id "${igw_id}"
    log "Attached IGW: ${igw_id}"

    local pub_subnet priv_subnet
    pub_subnet="$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${vpc_id}" \
        --cidr-block "${PUBLIC_SUBNET_CIDR}" --availability-zone "${AWS_REGION}a" \
        --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-public-a}]" \
        --query 'Subnet.SubnetId' --output text)"
    aws ec2 modify-subnet-attribute --region "${AWS_REGION}" --subnet-id "${pub_subnet}" --map-public-ip-on-launch

    priv_subnet="$(aws ec2 create-subnet --region "${AWS_REGION}" --vpc-id "${vpc_id}" \
        --cidr-block "${PRIVATE_SUBNET_CIDR}" --availability-zone "${AWS_REGION}b" \
        --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${PROJECT_TAG}-private-b}]" \
        --query 'Subnet.SubnetId' --output text)"
    log "Subnets created: public=${pub_subnet}, private=${priv_subnet}"

    local pub_rtb
    pub_rtb="$(aws ec2 create-route-table --region "${AWS_REGION}" --vpc-id "${vpc_id}" \
        --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${PROJECT_TAG}-public-rtb}]" \
        --query 'RouteTable.RouteTableId' --output text)"
    aws ec2 create-route --region "${AWS_REGION}" --route-table-id "${pub_rtb}" \
        --destination-cidr-block 0.0.0.0/0 --gateway-id "${igw_id}" >/dev/null
    aws ec2 associate-route-table --region "${AWS_REGION}" --subnet-id "${pub_subnet}" --route-table-id "${pub_rtb}" >/dev/null

    local edge_sg
    edge_sg="$(aws ec2 create-security-group --region "${AWS_REGION}" \
        --group-name "${PROJECT_TAG}-edge-sg" \
        --description "Allow HTTP/HTTPS globally and SSH from admin IP only" \
        --vpc-id "${vpc_id}" --query 'GroupId' --output text)"

    aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${edge_sg}" --protocol tcp --port 80 --cidr 0.0.0.0/0 >/dev/null
    aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${edge_sg}" --protocol tcp --port 443 --cidr 0.0.0.0/0 >/dev/null
    aws ec2 authorize-security-group-ingress --region "${AWS_REGION}" --group-id "${edge_sg}" --protocol tcp --port 22 --cidr "${MY_IP_CIDR}" >/dev/null

    log "Security Group created: ${edge_sg}"
    cat <<EOF

================ AWS NETWORK SUMMARY ================
VPC ID          : ${vpc_id}
Internet GW     : ${igw_id}
Public Subnet   : ${pub_subnet} (${PUBLIC_SUBNET_CIDR})
Private Subnet  : ${priv_subnet} (${PRIVATE_SUBNET_CIDR})
Edge Sec Group  : ${edge_sg} (80, 443 public; 22 -> ${MY_IP_CIDR})
=====================================================
EOF
}

main "$@"
