#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
#  Ecommerce Microservices — Full AWS Deployment Script
#  Covers every step from VPC creation to running ECS services.
#
#  Order of operations:
#    1.  VPC + Subnets + Internet Gateway + NAT Gateway + Route Tables
#    2.  Security Groups
#    3.  RDS PostgreSQL (order, inventory, payment, billing)
#    4.  Amazon MSK (Kafka)
#    5.  AWS Secrets Manager
#    6.  IAM Roles (ECS task execution + task role)
#    7.  ECR repositories + push images  (reuses push-to-ecr.sh)
#    8.  CloudWatch Log Groups
#    9.  Application Load Balancer + Target Groups + Listener Rules
#   10.  ECS Cluster
#   11.  ECS Task Definitions
#   12.  ECS Services
#   13.  Print summary
#
#  Usage:
#    chmod +x deploy-aws.sh
#    ./deploy-aws.sh --region us-east-1 --account-id 123456789012 --image-tag v1.0.0
#
#  Prerequisites:
#    - AWS CLI v2 configured (aws configure)
#    - Docker running (for image push)
#    - jq installed  (sudo apt-get install -y jq)
# ═══════════════════════════════════════════════════════════════════════════════
set -euo pipefail

# ─── Colours ──────────────────────────────────────────────────────────────────
CYAN='\033[0;36m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; RED='\033[0;31m'
BOLD='\033[1m'; NC='\033[0m'

step()    { echo -e "\n${CYAN}${BOLD}━━━ $1 ━━━${NC}"; }
info()    { echo -e "${YELLOW}  ▸ $1${NC}"; }
ok()      { echo -e "${GREEN}  ✔ $1${NC}"; }
fail()    { echo -e "${RED}  ✘ $1${NC}" >&2; exit 1; }
warn()    { echo -e "${YELLOW}  ⚠ $1${NC}"; }

# ─── Argument Defaults ────────────────────────────────────────────────────────
AWS_REGION=""
AWS_ACCOUNT_ID=""
IMAGE_TAG="latest"
APP_NAME="ecommerce"
ENVIRONMENT="prod"
MSK_KAFKA_VERSION="3.8.x"
DB_PASSWORD=""          # will be set via --db-password or prompted
DB_ENGINE_VERSION="auto" # auto-detect latest available postgres 15.x in region
MAIL_USERNAME=""
MAIL_PASSWORD=""
JWT_SECRET=""
FROM_STEP=1
SKIP_STEPS=()
CUSTOM_VPC_ID=""
CUSTOM_PRIVATE_SUBNETS=""

usage() {
    echo -e "\n${BOLD}Usage:${NC} ./deploy-aws.sh [options]\n"
    echo -e "${BOLD}Required:${NC}"
    echo "  --region        <region>       e.g. us-east-1"
    echo "  --account-id    <id>           12-digit AWS account ID"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    echo "  --tag           <tag>          Docker image tag (default: latest)"
    echo "  --app-name      <name>         Resource name prefix  (default: ecommerce)"
    echo "  --env           <env>          Environment label     (default: prod)"
    echo "  --db-password   <password>     RDS master password   (prompted if omitted)"
    echo "  --db-engine-version <version>  RDS PostgreSQL engine version (default: auto)"
    echo "  --msk-version   <version>      MSK Kafka version     (default: 3.8.x)"
    echo "  --mail-user     <email>        SMTP username"
    echo "  --mail-pass     <password>     SMTP password"
    echo "  --jwt-secret    <base64-key>   JWT secret (openssl rand -base64 32)"
    echo "  --vpc-id        <vpc-id>       Use an existing VPC (e.g. vpc-0123456789abcdef0)"
    echo "  --private-subnets <s1,s2>      Comma-separated private subnet IDs for existing VPC"
    echo "  --from-step     <n>            Resume deployment from step N (1-13, default: 1)"
    echo "  --skip-steps    <n,m,...>      Comma-separated step numbers to skip (e.g. 3,4)"
    echo "  --help                         Show this help"
    exit 0
}

# ─── Parse Arguments ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --region)       AWS_REGION="$2";       shift 2 ;;
        --account-id)   AWS_ACCOUNT_ID="$2";   shift 2 ;;
        --tag)          IMAGE_TAG="$2";        shift 2 ;;
        --app-name)     APP_NAME="$2";         shift 2 ;;
        --env)          ENVIRONMENT="$2";      shift 2 ;;
        --db-password)  DB_PASSWORD="$2";      shift 2 ;;
        --db-engine-version) DB_ENGINE_VERSION="$2"; shift 2 ;;
        --msk-version)  MSK_KAFKA_VERSION="$2"; shift 2 ;;
        --mail-user)    MAIL_USERNAME="$2";    shift 2 ;;
        --mail-pass)    MAIL_PASSWORD="$2";    shift 2 ;;
        --jwt-secret)   JWT_SECRET="$2";       shift 2 ;;
        --vpc-id)       CUSTOM_VPC_ID="$2";    shift 2 ;;
        --private-subnets) CUSTOM_PRIVATE_SUBNETS="$2"; shift 2 ;;
        --from-step)    FROM_STEP="$2";        shift 2 ;;
        --skip-steps)   IFS=',' read -ra SKIP_STEPS <<< "$2"; shift 2 ;;
        --help|-h)      usage ;;
        *) fail "Unknown option: $1" ;;
    esac
done

# ─── Validate ─────────────────────────────────────────────────────────────────
[[ -z "$AWS_REGION" || -z "$AWS_ACCOUNT_ID" ]] && fail "--region and --account-id are required."
[[ "$AWS_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]         || fail "Account ID must be 12 digits."
[[ -n "$CUSTOM_VPC_ID" && ! "$CUSTOM_VPC_ID" =~ ^vpc-[a-z0-9]+$ ]] && fail "--vpc-id must look like vpc-xxxxxxxx"

command -v aws  &>/dev/null || fail "aws CLI not found."
command -v jq   &>/dev/null || fail "jq not found (sudo apt-get install -y jq)."
command -v docker &>/dev/null || fail "docker not found."

# Prompt for secrets that were not supplied on the CLI
if [[ -z "$DB_PASSWORD" ]]; then
    read -rsp "  RDS master password: " DB_PASSWORD; echo
fi
if [[ -z "$JWT_SECRET" ]]; then
    JWT_SECRET=$(openssl rand -base64 32)
    warn "JWT_SECRET not provided — generated: ${JWT_SECRET}"
fi

ECR_REGISTRY="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# AZs (first two in the region)
AZ_A="${AWS_REGION}a"
AZ_B="${AWS_REGION}b"

if [[ -n "$CUSTOM_VPC_ID" ]]; then
    VPC_ID="$CUSTOM_VPC_ID"
fi

if [[ -n "$CUSTOM_PRIVATE_SUBNETS" ]]; then
    IFS=',' read -ra _CUSTOM_SUBNET_ARR <<< "$CUSTOM_PRIVATE_SUBNETS"
    PRIVATE_SUBNET_1="${_CUSTOM_SUBNET_ARR[0]:-}"
    PRIVATE_SUBNET_2="${_CUSTOM_SUBNET_ARR[1]:-}"
fi

# ─── Cross-step state variables ───────────────────────────────────────────────
# Populated by each step, or auto-discovered when steps are skipped.
VPC_ID="" PUBLIC_SUBNET_1="" PUBLIC_SUBNET_2="" PRIVATE_SUBNET_1="" PRIVATE_SUBNET_2=""
ALB_SG="" ECS_SG="" RDS_SG="" MSK_SG=""
ORDER_DB_HOST="" INVENTORY_DB_HOST="" PAYMENT_DB_HOST="" BILLING_DB_HOST=""
MSK_BOOTSTRAP=""
EXEC_ROLE_ARN="" TASK_ROLE_ARN=""
ALB_ARN="" ALB_DNS=""
TG_GATEWAY="" TG_ORDER="" TG_INVENTORY="" TG_PAYMENT="" TG_BILLING="" TG_NOTIFICATION=""
CLUSTER_ARN=""

# ─── Step-control helpers ─────────────────────────────────────────────────────
should_run_step() {
    local n="$1"
    (( n < FROM_STEP )) && return 1
    local s
    for s in "${SKIP_STEPS[@]+"${SKIP_STEPS[@]}"}" ; do
        (( s == n )) && return 1
    done
    return 0
}

discover_resources() {
    info "Discovering existing AWS resources (${APP_NAME} / ${AWS_REGION})..."

    # Step 1 — VPC & Subnets
    if [[ -z "$VPC_ID" ]]; then
        # Strategy 1: lookup by Name tag set in Step 1
        VPC_ID=$(aws ec2 describe-vpcs \
            --filters "Name=tag:Name,Values=${APP_NAME}-vpc" \
            --region "$AWS_REGION" --query "Vpcs[0].VpcId" --output text 2>/dev/null || echo "")
        [[ "$VPC_ID" == "None" ]] && VPC_ID=""
    fi
    if [[ -z "$VPC_ID" ]]; then
        # Strategy 2: find VPC via the MSK security group VpcId attribute
        VPC_ID=$(aws ec2 describe-security-groups \
            --filters "Name=group-name,Values=${APP_NAME}-msk-sg" \
            --region "$AWS_REGION" --query "SecurityGroups[0].VpcId" --output text 2>/dev/null || echo "")
        [[ "$VPC_ID" == "None" ]] && VPC_ID=""
        [[ -n "$VPC_ID" ]] && info "VPC resolved via security group: ${VPC_ID}"
    fi
    if [[ -z "$VPC_ID" ]]; then
        # Strategy 3: find VPC via the RDS DB subnet group
        VPC_ID=$(aws rds describe-db-subnet-groups \
            --db-subnet-group-name "${APP_NAME}-db-subnet-group" \
            --region "$AWS_REGION" --query "DBSubnetGroups[0].VpcId" --output text 2>/dev/null || echo "")
        [[ "$VPC_ID" == "None" ]] && VPC_ID=""
        [[ -n "$VPC_ID" ]] && info "VPC resolved via RDS subnet group: ${VPC_ID}"
    fi
    if [[ -n "$VPC_ID" ]]; then
        info "Using provided/discovered VPC: ${VPC_ID}"
    fi
    PUBLIC_SUBNET_1=$(aws ec2 describe-subnets \
        --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${APP_NAME}-public-1" \
        --region "$AWS_REGION" --query "Subnets[0].SubnetId" --output text 2>/dev/null || echo "")
    [[ "$PUBLIC_SUBNET_1" == "None" ]] && PUBLIC_SUBNET_1=""
    PUBLIC_SUBNET_2=$(aws ec2 describe-subnets \
        --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${APP_NAME}-public-2" \
        --region "$AWS_REGION" --query "Subnets[0].SubnetId" --output text 2>/dev/null || echo "")
    [[ "$PUBLIC_SUBNET_2" == "None" ]] && PUBLIC_SUBNET_2=""
    PRIVATE_SUBNET_1=$(aws ec2 describe-subnets \
        --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${APP_NAME}-private-1" \
        --region "$AWS_REGION" --query "Subnets[0].SubnetId" --output text 2>/dev/null || echo "")
    [[ "$PRIVATE_SUBNET_1" == "None" ]] && PRIVATE_SUBNET_1=""
    PRIVATE_SUBNET_2=$(aws ec2 describe-subnets \
        --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${APP_NAME}-private-2" \
        --region "$AWS_REGION" --query "Subnets[0].SubnetId" --output text 2>/dev/null || echo "")
    [[ "$PRIVATE_SUBNET_2" == "None" ]] && PRIVATE_SUBNET_2=""
    
    if [[ -n "$VPC_ID" ]]; then
        ok "VPC: $VPC_ID"
        [[ -n "$PRIVATE_SUBNET_1" && -n "$PRIVATE_SUBNET_2" ]] && ok "Private subnets: $PRIVATE_SUBNET_1, $PRIVATE_SUBNET_2" || \
            warn "Private subnets not found — they will be auto-resolved in Step 4."
    else
        warn "VPC could not be resolved automatically. Use --vpc-id <id> to specify it explicitly."
    fi

    # Step 2 — Security Groups
    ALB_SG=$(aws ec2 describe-security-groups \
        --filters "Name=group-name,Values=${APP_NAME}-alb-sg" \
        --region "$AWS_REGION" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || echo "")
    [[ "$ALB_SG" == "None" ]] && ALB_SG=""
    ECS_SG=$(aws ec2 describe-security-groups \
        --filters "Name=group-name,Values=${APP_NAME}-ecs-sg" \
        --region "$AWS_REGION" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || echo "")
    [[ "$ECS_SG" == "None" ]] && ECS_SG=""
    RDS_SG=$(aws ec2 describe-security-groups \
        --filters "Name=group-name,Values=${APP_NAME}-rds-sg" \
        --region "$AWS_REGION" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || echo "")
    [[ "$RDS_SG" == "None" ]] && RDS_SG=""
    MSK_SG=$(aws ec2 describe-security-groups \
        --filters "Name=group-name,Values=${APP_NAME}-msk-sg" \
        --region "$AWS_REGION" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || echo "")
    [[ "$MSK_SG" == "None" ]] && MSK_SG=""

    # Step 3 — RDS Endpoints
    ORDER_DB_HOST=$(aws rds describe-db-instances \
        --db-instance-identifier "${APP_NAME}-order-db" \
        --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text 2>/dev/null || echo "")
    [[ "$ORDER_DB_HOST" == "None" ]] && ORDER_DB_HOST=""
    INVENTORY_DB_HOST=$(aws rds describe-db-instances \
        --db-instance-identifier "${APP_NAME}-inventory-db" \
        --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text 2>/dev/null || echo "")
    [[ "$INVENTORY_DB_HOST" == "None" ]] && INVENTORY_DB_HOST=""
    PAYMENT_DB_HOST=$(aws rds describe-db-instances \
        --db-instance-identifier "${APP_NAME}-payment-db" \
        --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text 2>/dev/null || echo "")
    [[ "$PAYMENT_DB_HOST" == "None" ]] && PAYMENT_DB_HOST=""
    BILLING_DB_HOST=$(aws rds describe-db-instances \
        --db-instance-identifier "${APP_NAME}-billing-db" \
        --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text 2>/dev/null || echo "")
    [[ "$BILLING_DB_HOST" == "None" ]] && BILLING_DB_HOST=""
    [[ -n "$ORDER_DB_HOST" ]] && ok "RDS order-db: $ORDER_DB_HOST"

    # Step 4 — MSK Bootstrap Brokers
    local MSK_CLUSTER_ARN_TMP
    MSK_CLUSTER_ARN_TMP=$(aws kafka list-clusters \
        --cluster-name-filter "${APP_NAME}-kafka" \
        --region "$AWS_REGION" --query "ClusterInfoList[0].ClusterArn" --output text 2>/dev/null || echo "")
    [[ "$MSK_CLUSTER_ARN_TMP" == "None" ]] && MSK_CLUSTER_ARN_TMP=""
    if [[ -n "$MSK_CLUSTER_ARN_TMP" ]]; then
        MSK_BOOTSTRAP=$(aws kafka get-bootstrap-brokers \
            --cluster-arn "$MSK_CLUSTER_ARN_TMP" \
            --region "$AWS_REGION" --query "BootstrapBrokerString" --output text 2>/dev/null || echo "")
        [[ "$MSK_BOOTSTRAP" == "None" ]] && MSK_BOOTSTRAP=""
        [[ -n "$MSK_BOOTSTRAP" ]] && ok "MSK bootstrap: $MSK_BOOTSTRAP"
    fi

    # Step 6 — IAM Role ARNs (derived from naming convention)
    EXEC_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${APP_NAME}-ecs-execution-role"
    TASK_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${APP_NAME}-ecs-task-role"

    # Step 9 — ALB & Target Groups
    ALB_ARN=$(aws elbv2 describe-load-balancers \
        --names "${APP_NAME}-alb" \
        --region "$AWS_REGION" --query "LoadBalancers[0].LoadBalancerArn" --output text 2>/dev/null || echo "")
    [[ "$ALB_ARN" == "None" ]] && ALB_ARN=""
    if [[ -n "$ALB_ARN" ]]; then
        ALB_DNS=$(aws elbv2 describe-load-balancers \
            --load-balancer-arns "$ALB_ARN" \
            --region "$AWS_REGION" --query "LoadBalancers[0].DNSName" --output text 2>/dev/null || echo "")
        [[ "$ALB_DNS" == "None" ]] && ALB_DNS=""
        [[ -n "$ALB_DNS" ]] && ok "ALB: $ALB_DNS"
        TG_GATEWAY=$(aws elbv2 describe-target-groups --names "${APP_NAME}-gateway-tg" \
            --region "$AWS_REGION" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || echo "")
        [[ "$TG_GATEWAY" == "None" ]] && TG_GATEWAY=""
        TG_ORDER=$(aws elbv2 describe-target-groups --names "${APP_NAME}-order-tg" \
            --region "$AWS_REGION" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || echo "")
        [[ "$TG_ORDER" == "None" ]] && TG_ORDER=""
        TG_INVENTORY=$(aws elbv2 describe-target-groups --names "${APP_NAME}-inventory-tg" \
            --region "$AWS_REGION" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || echo "")
        [[ "$TG_INVENTORY" == "None" ]] && TG_INVENTORY=""
        TG_PAYMENT=$(aws elbv2 describe-target-groups --names "${APP_NAME}-payment-tg" \
            --region "$AWS_REGION" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || echo "")
        [[ "$TG_PAYMENT" == "None" ]] && TG_PAYMENT=""
        TG_BILLING=$(aws elbv2 describe-target-groups --names "${APP_NAME}-billing-tg" \
            --region "$AWS_REGION" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || echo "")
        [[ "$TG_BILLING" == "None" ]] && TG_BILLING=""
        TG_NOTIFICATION=$(aws elbv2 describe-target-groups --names "${APP_NAME}-notif-tg" \
            --region "$AWS_REGION" --query "TargetGroups[0].TargetGroupArn" --output text 2>/dev/null || echo "")
        [[ "$TG_NOTIFICATION" == "None" ]] && TG_NOTIFICATION=""
    fi

    # Step 10 — ECS Cluster ARN (derived)
    CLUSTER_ARN="arn:aws:ecs:${AWS_REGION}:${AWS_ACCOUNT_ID}:cluster/${APP_NAME}-cluster"

    ok "Resource discovery complete."
}

echo -e "\n${CYAN}${BOLD}══════════════════════════════════════════════════════${NC}"
echo -e "${CYAN}${BOLD}  Ecommerce — Full AWS Deployment${NC}"
echo -e "${CYAN}${BOLD}  Region  : ${AWS_REGION}${NC}"
echo -e "${CYAN}${BOLD}  Account : ${AWS_ACCOUNT_ID}${NC}"
echo -e "${CYAN}${BOLD}  Tag     : ${IMAGE_TAG}${NC}"
echo -e "${CYAN}${BOLD}══════════════════════════════════════════════════════${NC}"

if (( FROM_STEP > 1 )) || [[ ${#SKIP_STEPS[@]} -gt 0 ]] || [[ -n "$CUSTOM_VPC_ID" ]]; then
    step "Pre-flight: discovering existing AWS resources for skipped steps..."
    info "FROM_STEP=${FROM_STEP}  SKIP_STEPS=$(IFS=','; echo "${SKIP_STEPS[*]+"${SKIP_STEPS[*]}"}")"
    [[ -n "$CUSTOM_VPC_ID" ]] && info "CUSTOM_VPC_ID=${CUSTOM_VPC_ID}"
    [[ -n "$CUSTOM_PRIVATE_SUBNETS" ]] && info "CUSTOM_PRIVATE_SUBNETS=${CUSTOM_PRIVATE_SUBNETS}"
    discover_resources
fi

# ═══════════════════════════════════════════════════════════════════════════════
# STEP 1 — VPC + NETWORKING
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 1 — VPC + Networking"
if should_run_step 1; then
# ── VPC ──────────────────────────────────────────────────────────────────────
info "Creating VPC (10.0.0.0/16)..."
VPC_ID=$(aws ec2 create-vpc \
    --cidr-block 10.0.0.0/16 \
    --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${APP_NAME}-vpc},{Key=Environment,Value=${ENVIRONMENT}}]" \
    --region "$AWS_REGION" \
    --query "Vpc.VpcId" --output text)
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames --region "$AWS_REGION"
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-support    --region "$AWS_REGION"
ok "VPC: $VPC_ID"

# ── Subnets ───────────────────────────────────────────────────────────────────
info "Creating public subnets..."
PUBLIC_SUBNET_1=$(aws ec2 create-subnet \
    --vpc-id "$VPC_ID" --cidr-block 10.0.1.0/24 --availability-zone "$AZ_A" \
    --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${APP_NAME}-public-1},{Key=Type,Value=public}]" \
    --region "$AWS_REGION" --query "Subnet.SubnetId" --output text)
PUBLIC_SUBNET_2=$(aws ec2 create-subnet \
    --vpc-id "$VPC_ID" --cidr-block 10.0.2.0/24 --availability-zone "$AZ_B" \
    --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${APP_NAME}-public-2},{Key=Type,Value=public}]" \
    --region "$AWS_REGION" --query "Subnet.SubnetId" --output text)
aws ec2 modify-subnet-attribute --subnet-id "$PUBLIC_SUBNET_1" --map-public-ip-on-launch --region "$AWS_REGION"
aws ec2 modify-subnet-attribute --subnet-id "$PUBLIC_SUBNET_2" --map-public-ip-on-launch --region "$AWS_REGION"
ok "Public subnets: $PUBLIC_SUBNET_1, $PUBLIC_SUBNET_2"

info "Creating private subnets..."
PRIVATE_SUBNET_1=$(aws ec2 create-subnet \
    --vpc-id "$VPC_ID" --cidr-block 10.0.3.0/24 --availability-zone "$AZ_A" \
    --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${APP_NAME}-private-1},{Key=Type,Value=private}]" \
    --region "$AWS_REGION" --query "Subnet.SubnetId" --output text)
PRIVATE_SUBNET_2=$(aws ec2 create-subnet \
    --vpc-id "$VPC_ID" --cidr-block 10.0.4.0/24 --availability-zone "$AZ_B" \
    --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${APP_NAME}-private-2},{Key=Type,Value=private}]" \
    --region "$AWS_REGION" --query "Subnet.SubnetId" --output text)
ok "Private subnets: $PRIVATE_SUBNET_1, $PRIVATE_SUBNET_2"

# ── Internet Gateway ──────────────────────────────────────────────────────────
info "Creating Internet Gateway..."
IGW_ID=$(aws ec2 create-internet-gateway \
    --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=${APP_NAME}-igw}]" \
    --region "$AWS_REGION" --query "InternetGateway.InternetGatewayId" --output text)
aws ec2 attach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" --region "$AWS_REGION"
ok "Internet Gateway: $IGW_ID"

# ── NAT Gateway (public subnet 1) ─────────────────────────────────────────────
info "Allocating Elastic IP for NAT Gateway..."
EIP_ALLOC=$(aws ec2 allocate-address --domain vpc --region "$AWS_REGION" --query "AllocationId" --output text)
info "Creating NAT Gateway (takes ~2 minutes)..."
NAT_GW_ID=$(aws ec2 create-nat-gateway \
    --subnet-id "$PUBLIC_SUBNET_1" \
    --allocation-id "$EIP_ALLOC" \
    --tag-specifications "ResourceType=natgateway,Tags=[{Key=Name,Value=${APP_NAME}-nat}]" \
    --region "$AWS_REGION" --query "NatGateway.NatGatewayId" --output text)
info "Waiting for NAT Gateway to become available..."
aws ec2 wait nat-gateway-available --nat-gateway-ids "$NAT_GW_ID" --region "$AWS_REGION"
ok "NAT Gateway: $NAT_GW_ID"

# ── Route Tables ──────────────────────────────────────────────────────────────
info "Configuring public route table (→ IGW)..."
PUBLIC_RT=$(aws ec2 create-route-table \
    --vpc-id "$VPC_ID" \
    --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${APP_NAME}-public-rt}]" \
    --region "$AWS_REGION" --query "RouteTable.RouteTableId" --output text)
aws ec2 create-route --route-table-id "$PUBLIC_RT" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" --region "$AWS_REGION" > /dev/null
aws ec2 associate-route-table --route-table-id "$PUBLIC_RT" --subnet-id "$PUBLIC_SUBNET_1" --region "$AWS_REGION" > /dev/null
aws ec2 associate-route-table --route-table-id "$PUBLIC_RT" --subnet-id "$PUBLIC_SUBNET_2" --region "$AWS_REGION" > /dev/null
ok "Public route table: $PUBLIC_RT"

info "Configuring private route table (→ NAT)..."
PRIVATE_RT=$(aws ec2 create-route-table \
    --vpc-id "$VPC_ID" \
    --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${APP_NAME}-private-rt}]" \
    --region "$AWS_REGION" --query "RouteTable.RouteTableId" --output text)
aws ec2 create-route --route-table-id "$PRIVATE_RT" --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "$NAT_GW_ID" --region "$AWS_REGION" > /dev/null
aws ec2 associate-route-table --route-table-id "$PRIVATE_RT" --subnet-id "$PRIVATE_SUBNET_1" --region "$AWS_REGION" > /dev/null
aws ec2 associate-route-table --route-table-id "$PRIVATE_RT" --subnet-id "$PRIVATE_SUBNET_2" --region "$AWS_REGION" > /dev/null
ok "Private route table: $PRIVATE_RT"

fi # end STEP 1
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 2 — SECURITY GROUPS
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 2 — Security Groups"
if should_run_step 2; then

# ALB — accepts HTTP/HTTPS from internet
ALB_SG=$(aws ec2 create-security-group \
    --group-name "${APP_NAME}-alb-sg" --description "ALB - HTTP/HTTPS from internet" \
    --vpc-id "$VPC_ID" --region "$AWS_REGION" --query "GroupId" --output text)
aws ec2 create-tags --resources "$ALB_SG" --tags "Key=Name,Value=${APP_NAME}-alb-sg" --region "$AWS_REGION"
aws ec2 authorize-security-group-ingress --group-id "$ALB_SG" --protocol tcp --port 80   --cidr 0.0.0.0/0 --region "$AWS_REGION" > /dev/null
aws ec2 authorize-security-group-ingress --group-id "$ALB_SG" --protocol tcp --port 443  --cidr 0.0.0.0/0 --region "$AWS_REGION" > /dev/null
ok "ALB SG: $ALB_SG"

# ECS — accepts traffic from ALB only
ECS_SG=$(aws ec2 create-security-group \
    --group-name "${APP_NAME}-ecs-sg" --description "ECS tasks - traffic from ALB" \
    --vpc-id "$VPC_ID" --region "$AWS_REGION" --query "GroupId" --output text)
aws ec2 create-tags --resources "$ECS_SG" --tags "Key=Name,Value=${APP_NAME}-ecs-sg" --region "$AWS_REGION"
aws ec2 authorize-security-group-ingress --group-id "$ECS_SG" \
    --protocol tcp --port 8080 --port 8085 --source-group "$ALB_SG" --region "$AWS_REGION" > /dev/null
# Allow all ports within ECS SG (inter-service communication)
aws ec2 authorize-security-group-ingress --group-id "$ECS_SG" \
    --protocol tcp --port 8080 --port 8085 --source-group "$ECS_SG" --region "$AWS_REGION" > /dev/null
ok "ECS SG: $ECS_SG"

# RDS — accepts PostgreSQL from ECS only
RDS_SG=$(aws ec2 create-security-group \
    --group-name "${APP_NAME}-rds-sg" --description "RDS PostgreSQL - from ECS" \
    --vpc-id "$VPC_ID" --region "$AWS_REGION" --query "GroupId" --output text)
aws ec2 create-tags --resources "$RDS_SG" --tags "Key=Name,Value=${APP_NAME}-rds-sg" --region "$AWS_REGION"
aws ec2 authorize-security-group-ingress --group-id "$RDS_SG" \
    --protocol tcp --port 5432 --source-group "$ECS_SG" --region "$AWS_REGION" > /dev/null
ok "RDS SG: $RDS_SG"

# MSK — accepts Kafka from ECS only
MSK_SG=$(aws ec2 create-security-group \
    --group-name "${APP_NAME}-msk-sg" --description "MSK Kafka - from ECS" \
    --vpc-id "$VPC_ID" --region "$AWS_REGION" --query "GroupId" --output text)
aws ec2 create-tags --resources "$MSK_SG" --tags "Key=Name,Value=${APP_NAME}-msk-sg" --region "$AWS_REGION"
aws ec2 authorize-security-group-ingress --group-id "$MSK_SG" \
    --protocol tcp --port 9092 --source-group "$ECS_SG" --region "$AWS_REGION" > /dev/null
aws ec2 authorize-security-group-ingress --group-id "$MSK_SG" \
    --protocol tcp --port 9094 --source-group "$ECS_SG" --region "$AWS_REGION" > /dev/null
ok "MSK SG: $MSK_SG"

fi # end STEP 2
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 3 — RDS POSTGRESQL INSTANCES
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 3 — RDS PostgreSQL Databases"
if should_run_step 3; then

# Shared DB subnet group
info "Creating RDS subnet group..."
aws rds create-db-subnet-group \
    --db-subnet-group-name "${APP_NAME}-db-subnet-group" \
    --db-subnet-group-description "Ecommerce RDS private subnets" \
    --subnet-ids "$PRIVATE_SUBNET_1" "$PRIVATE_SUBNET_2" \
    --region "$AWS_REGION" > /dev/null
ok "RDS subnet group created."

# Resolve an engine version supported in the selected region.
# Default behavior picks the latest available PostgreSQL 15.x for compatibility.
RESOLVED_DB_ENGINE_VERSION=""
if [[ "$DB_ENGINE_VERSION" == "auto" ]]; then
    RESOLVED_DB_ENGINE_VERSION=$(aws rds describe-db-engine-versions \
        --engine postgres \
        --region "$AWS_REGION" \
        --query "DBEngineVersions[].EngineVersion" \
        --output text \
        | tr '\t' '\n' \
        | grep '^15\.' \
        | sort -V \
        | tail -n 1 || true)

    if [[ -n "$RESOLVED_DB_ENGINE_VERSION" && "$RESOLVED_DB_ENGINE_VERSION" != "None" ]]; then
        ok "Using auto-detected PostgreSQL engine version: ${RESOLVED_DB_ENGINE_VERSION}"
    else
        warn "No PostgreSQL 15.x found in ${AWS_REGION}; letting AWS choose default postgres engine version."
        RESOLVED_DB_ENGINE_VERSION=""
    fi
else
    RESOLVED_DB_ENGINE_VERSION="$DB_ENGINE_VERSION"
    ok "Using user-provided PostgreSQL engine version: ${RESOLVED_DB_ENGINE_VERSION}"
fi

# Helper to create an RDS instance
create_rds() {
    local DB_IDENTIFIER="$1"
    local DB_NAME="$2"
    local DB_PORT="$3"
    local ENGINE_ARGS=()
    if [[ -n "$RESOLVED_DB_ENGINE_VERSION" ]]; then
        ENGINE_ARGS+=(--engine-version "$RESOLVED_DB_ENGINE_VERSION")
    fi

    info "Creating RDS: ${DB_IDENTIFIER} (db=${DB_NAME})..."
    aws rds create-db-instance \
        --db-instance-identifier "${APP_NAME}-${DB_IDENTIFIER}" \
        --db-instance-class db.t3.micro \
        --engine postgres \
        "${ENGINE_ARGS[@]}" \
        --master-username postgres \
        --master-user-password "$DB_PASSWORD" \
        --db-name "$DB_NAME" \
        --port "$DB_PORT" \
        --vpc-security-group-ids "$RDS_SG" \
        --db-subnet-group-name "${APP_NAME}-db-subnet-group" \
        --backup-retention-period 7 \
        --storage-type gp3 \
        --allocated-storage 20 \
        --no-multi-az \
        --no-publicly-accessible \
        --deletion-protection \
        --region "$AWS_REGION" > /dev/null
    ok "RDS ${DB_IDENTIFIER} creation initiated."
}

create_rds "order-db"     "orderdb"     5432
create_rds "inventory-db" "inventorydb" 5432
create_rds "payment-db"   "paymentdb"   5432
create_rds "billing-db"   "billingdb"   5432

info "Waiting for all RDS instances to become available (may take 5–10 min)..."
for DB in order-db inventory-db payment-db billing-db; do
    aws rds wait db-instance-available \
        --db-instance-identifier "${APP_NAME}-${DB}" \
        --region "$AWS_REGION"
    ok "${APP_NAME}-${DB} is available."
done

# Retrieve RDS endpoints
ORDER_DB_HOST=$(aws rds describe-db-instances  --db-instance-identifier "${APP_NAME}-order-db"     --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text)
INVENTORY_DB_HOST=$(aws rds describe-db-instances --db-instance-identifier "${APP_NAME}-inventory-db" --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text)
PAYMENT_DB_HOST=$(aws rds describe-db-instances  --db-instance-identifier "${APP_NAME}-payment-db"   --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text)
BILLING_DB_HOST=$(aws rds describe-db-instances  --db-instance-identifier "${APP_NAME}-billing-db"   --region "$AWS_REGION" --query "DBInstances[0].Endpoint.Address" --output text)
ok "RDS endpoints retrieved."

fi # end STEP 3
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 4 — AMAZON MSK (KAFKA)
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 4 — Amazon MSK (Kafka)"
if should_run_step 4; then

info "Creating MSK cluster configuration..."
MSK_CONFIG_ARN=$(aws kafka create-configuration \
    --name "${APP_NAME}-kafka-config" \
    --kafka-versions "$MSK_KAFKA_VERSION" \
    --server-properties "$(echo 'auto.create.topics.enable=true
default.replication.factor=2
min.insync.replicas=1
num.partitions=3
log.retention.hours=168' | base64 -w 0)" \
    --region "$AWS_REGION" \
    --query "Arn" --output text)
ok "MSK config: $MSK_CONFIG_ARN"

# Validate that we have 2 distinct private subnets (required for MSK multi-AZ)
if [[ -z "$PRIVATE_SUBNET_1" || -z "$PRIVATE_SUBNET_2" || "$PRIVATE_SUBNET_1" == "$PRIVATE_SUBNET_2" ]]; then
    warn "Subnet variables are missing/duplicated. Attempting auto-discovery of 2 unique private subnets in VPC ${VPC_ID}..."

    mapfile -t DISCOVERED_PRIVATE_SUBNETS < <(aws ec2 describe-subnets \
        --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Type,Values=private" \
        --region "$AWS_REGION" \
        --query 'Subnets[].SubnetId' \
        --output text 2>/dev/null | tr '\t' '\n' | awk 'NF' | sort -u)

    if (( ${#DISCOVERED_PRIVATE_SUBNETS[@]} >= 2 )); then
        PRIVATE_SUBNET_1="${DISCOVERED_PRIVATE_SUBNETS[0]}"
        PRIVATE_SUBNET_2="${DISCOVERED_PRIVATE_SUBNETS[1]}"
    else
        # Fallback for existing VPCs without Type=private tag: pick first two unique subnets in VPC
        mapfile -t DISCOVERED_ANY_SUBNETS < <(aws ec2 describe-subnets \
            --filters "Name=vpc-id,Values=${VPC_ID}" \
            --region "$AWS_REGION" \
            --query 'Subnets[].SubnetId' \
            --output text 2>/dev/null | tr '\t' '\n' | awk 'NF' | sort -u)
        if (( ${#DISCOVERED_ANY_SUBNETS[@]} >= 2 )); then
            PRIVATE_SUBNET_1="${DISCOVERED_ANY_SUBNETS[0]}"
            PRIVATE_SUBNET_2="${DISCOVERED_ANY_SUBNETS[1]}"
            warn "Using fallback subnets without Type=private tag: ${PRIVATE_SUBNET_1}, ${PRIVATE_SUBNET_2}"
        fi
    fi
fi

if [[ -z "$PRIVATE_SUBNET_1" || -z "$PRIVATE_SUBNET_2" ]]; then
    fail "MSK requires 2 private subnets but could not resolve them. Run step 1 first or verify subnet tags (Type=private) in VPC ${VPC_ID}."
fi
if [[ "$PRIVATE_SUBNET_1" == "$PRIVATE_SUBNET_2" ]]; then
    fail "MSK requires 2 distinct subnet IDs, but both resolved to ${PRIVATE_SUBNET_1}."
fi
if [[ -z "$MSK_SG" ]]; then
    fail "MSK requires MSK_SG (security group) to be set. Run step 2 to create security groups."
fi
info "MSK prerequisites validated:"
info "  Subnets  : $PRIVATE_SUBNET_1, $PRIVATE_SUBNET_2"
info "  Security Group: $MSK_SG"

info "Creating MSK cluster (2 brokers, may take 15–20 min)..."
MSK_CLUSTER_ARN=$(aws kafka create-cluster \
    --cluster-name "${APP_NAME}-kafka" \
    --kafka-version "$MSK_KAFKA_VERSION" \
    --number-of-broker-nodes 2 \
    --broker-node-group-info "{
        \"InstanceType\": \"kafka.t3.small\",
        \"ClientSubnets\": [\"${PRIVATE_SUBNET_1}\", \"${PRIVATE_SUBNET_2}\"],
        \"SecurityGroups\": [\"${MSK_SG}\"],
        \"StorageInfo\": {\"EbsStorageInfo\": {\"VolumeSize\": 20}}
    }" \
    --configuration-info "{\"Arn\": \"${MSK_CONFIG_ARN}\", \"Revision\": 1}" \
    --encryption-info "{\"EncryptionInTransit\": {\"ClientBroker\": \"TLS_PLAINTEXT\", \"InCluster\": true}}" \
    --region "$AWS_REGION" \
    --query "ClusterArn" --output text)

info "Waiting for MSK cluster to become active (this can take 15-20 minutes)..."
while true; do
    MSK_STATE=$(aws kafka describe-cluster \
        --cluster-arn "$MSK_CLUSTER_ARN" \
        --region "$AWS_REGION" \
        --query "ClusterInfo.State" --output text 2>/dev/null || echo "UNKNOWN")
    if [[ "$MSK_STATE" == "ACTIVE" ]]; then
        break
    elif [[ "$MSK_STATE" == "FAILED" || "$MSK_STATE" == "DELETING" ]]; then
        fail "MSK cluster entered state '${MSK_STATE}'. Check AWS console for details."
    fi
    info "  MSK state: ${MSK_STATE} — sleeping 60s..."
    sleep 60
done
ok "MSK cluster is ACTIVE."
MSK_BOOTSTRAP=$(aws kafka get-bootstrap-brokers \
    --cluster-arn "$MSK_CLUSTER_ARN" \
    --region "$AWS_REGION" \
    --query "BootstrapBrokerString" --output text)
ok "MSK cluster active. Bootstrap brokers: ${MSK_BOOTSTRAP}"

fi # end STEP 4
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 5 — AWS SECRETS MANAGER
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 5 — Secrets Manager"
if should_run_step 5; then

store_secret() {
    local NAME="$1"
    local VALUE="$2"
    if aws secretsmanager describe-secret --secret-id "$NAME" --region "$AWS_REGION" &>/dev/null; then
        aws secretsmanager put-secret-value --secret-id "$NAME" --secret-string "$VALUE" --region "$AWS_REGION" > /dev/null
        warn "Updated existing secret: $NAME"
    else
        aws secretsmanager create-secret --name "$NAME" --secret-string "$VALUE" --region "$AWS_REGION" > /dev/null
        ok "Created secret: $NAME"
    fi
}

store_secret "/${APP_NAME}/db/password"    "$DB_PASSWORD"
store_secret "/${APP_NAME}/jwt/secret"     "$JWT_SECRET"
store_secret "/${APP_NAME}/mail/username"  "${MAIL_USERNAME:-changeme}"
store_secret "/${APP_NAME}/mail/password"  "${MAIL_PASSWORD:-changeme}"

fi # end STEP 5
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 6 — IAM ROLES
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 6 — IAM Roles"
if should_run_step 6; then

TRUST_POLICY='{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {"Service": "ecs-tasks.amazonaws.com"},
    "Action": "sts:AssumeRole"
  }]
}'

# ECS Task Execution Role (pull images, write logs, read secrets)
EXEC_ROLE_NAME="${APP_NAME}-ecs-execution-role"
if aws iam get-role --role-name "$EXEC_ROLE_NAME" &>/dev/null; then
    warn "IAM role ${EXEC_ROLE_NAME} already exists — skipping creation."
else
    aws iam create-role \
        --role-name "$EXEC_ROLE_NAME" \
        --assume-role-policy-document "$TRUST_POLICY" > /dev/null
    aws iam attach-role-policy --role-name "$EXEC_ROLE_NAME" \
        --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
    # Allow reading secrets
    aws iam attach-role-policy --role-name "$EXEC_ROLE_NAME" \
        --policy-arn arn:aws:iam::aws:policy/SecretsManagerReadWrite
    ok "Created IAM execution role: $EXEC_ROLE_NAME"
fi
EXEC_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${EXEC_ROLE_NAME}"

# ECS Task Role (app-level AWS access)
TASK_ROLE_NAME="${APP_NAME}-ecs-task-role"
if aws iam get-role --role-name "$TASK_ROLE_NAME" &>/dev/null; then
    warn "IAM role ${TASK_ROLE_NAME} already exists — skipping creation."
else
    aws iam create-role \
        --role-name "$TASK_ROLE_NAME" \
        --assume-role-policy-document "$TRUST_POLICY" > /dev/null
    ok "Created IAM task role: $TASK_ROLE_NAME"
fi
TASK_ROLE_ARN="arn:aws:iam::${AWS_ACCOUNT_ID}:role/${TASK_ROLE_NAME}"

fi # end STEP 6
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 7 — ECR + PUSH IMAGES
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 7 — ECR Repositories + Push Images"
if should_run_step 7; then

info "Pushing Docker images to ECR (using push-to-ecr.sh)..."
bash "${SCRIPT_DIR}/push-to-ecr.sh" \
    --region "$AWS_REGION" \
    --account-id "$AWS_ACCOUNT_ID" \
    --tag "$IMAGE_TAG" \
    --build
ok "All images pushed to ECR."

fi # end STEP 7
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 8 — CLOUDWATCH LOG GROUPS
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 8 — CloudWatch Log Groups"
if should_run_step 8; then

for SVC in api-gateway order-service inventory-service payment-service billing-service notification-service; do
    aws logs create-log-group \
        --log-group-name "/ecs/${APP_NAME}/${SVC}" \
        --region "$AWS_REGION" 2>/dev/null || true
    aws logs put-retention-policy \
        --log-group-name "/ecs/${APP_NAME}/${SVC}" \
        --retention-in-days 30 \
        --region "$AWS_REGION"
    ok "Log group: /ecs/${APP_NAME}/${SVC}"
done

fi # end STEP 8
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 9 — APPLICATION LOAD BALANCER
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 9 — Application Load Balancer"
if should_run_step 9; then

info "Creating ALB..."
ALB_ARN=$(aws elbv2 create-load-balancer \
    --name "${APP_NAME}-alb" \
    --subnets "$PUBLIC_SUBNET_1" "$PUBLIC_SUBNET_2" \
    --security-groups "$ALB_SG" \
    --scheme internet-facing \
    --type application \
    --ip-address-type ipv4 \
    --tags "Key=Name,Value=${APP_NAME}-alb" \
    --region "$AWS_REGION" \
    --query "LoadBalancers[0].LoadBalancerArn" --output text)
ALB_DNS=$(aws elbv2 describe-load-balancers \
    --load-balancer-arns "$ALB_ARN" \
    --region "$AWS_REGION" \
    --query "LoadBalancers[0].DNSName" --output text)
ok "ALB: $ALB_ARN"
ok "ALB DNS: $ALB_DNS"

# ── Target Groups ─────────────────────────────────────────────────────────────
info "Creating target groups..."

create_tg() {
    local NAME="$1"
    local PORT="$2"
    local HEALTH_PATH="${3:-/actuator/health}"
    aws elbv2 create-target-group \
        --name "${APP_NAME}-${NAME}-tg" \
        --protocol HTTP \
        --port "$PORT" \
        --vpc-id "$VPC_ID" \
        --target-type ip \
        --health-check-path "$HEALTH_PATH" \
        --health-check-interval-seconds 30 \
        --healthy-threshold-count 2 \
        --unhealthy-threshold-count 3 \
        --region "$AWS_REGION" \
        --query "TargetGroups[0].TargetGroupArn" --output text
}

TG_GATEWAY=$(create_tg    "gateway"      8080 "/actuator/health")
TG_ORDER=$(create_tg      "order"        8081 "/actuator/health")
TG_INVENTORY=$(create_tg  "inventory"    8082 "/actuator/health")
TG_PAYMENT=$(create_tg    "payment"      8083 "/actuator/health")
TG_BILLING=$(create_tg    "billing"      8084 "/actuator/health")
TG_NOTIFICATION=$(create_tg "notif"      8085 "/actuator/health")
ok "All target groups created."

# ── ALB Listener + Rules ──────────────────────────────────────────────────────
info "Creating ALB listener (HTTP:80) with routing rules..."
LISTENER_ARN=$(aws elbv2 create-listener \
    --load-balancer-arn "$ALB_ARN" \
    --protocol HTTP \
    --port 80 \
    --default-actions "Type=forward,TargetGroupArn=${TG_GATEWAY}" \
    --region "$AWS_REGION" \
    --query "Listeners[0].ListenerArn" --output text)

# Path-based routing rules (priority 1–5; default → api-gateway)
add_rule() {
    local PRIORITY="$1"
    local PATH_PATTERN="$2"
    local TG_ARN="$3"
    aws elbv2 create-rule \
        --listener-arn "$LISTENER_ARN" \
        --priority "$PRIORITY" \
        --conditions "Field=path-pattern,Values=${PATH_PATTERN}" \
        --actions "Type=forward,TargetGroupArn=${TG_ARN}" \
        --region "$AWS_REGION" > /dev/null
}

add_rule 10 "/api/orders/*"        "$TG_ORDER"
add_rule 20 "/api/inventory/*"     "$TG_INVENTORY"
add_rule 30 "/api/payments/*"      "$TG_PAYMENT"
add_rule 40 "/api/billing/*"       "$TG_BILLING"
add_rule 50 "/api/notifications/*" "$TG_NOTIFICATION"
add_rule 60 "/swagger-ui*"         "$TG_GATEWAY"
add_rule 70 "/v3/api-docs*"        "$TG_GATEWAY"
ok "ALB listener and routing rules created."

fi # end STEP 9
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 10 — ECS CLUSTER
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 10 — ECS Cluster"
if should_run_step 10; then

CLUSTER_ARN=$(aws ecs create-cluster \
    --cluster-name "${APP_NAME}-cluster" \
    --capacity-providers FARGATE FARGATE_SPOT \
    --default-capacity-provider-strategy \
        capacityProvider=FARGATE,weight=1,base=1 \
        capacityProvider=FARGATE_SPOT,weight=4,base=0 \
    --settings name=containerInsights,value=enabled \
    --tags key=Name,value="${APP_NAME}-cluster" \
    --region "$AWS_REGION" \
    --query "cluster.clusterArn" --output text)
ok "ECS Cluster: $CLUSTER_ARN"

fi # end STEP 10
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 11 — ECS TASK DEFINITIONS
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 11 — ECS Task Definitions"
if should_run_step 11; then

register_task() {
    local FAMILY="$1"
    local CONTAINER_DEF="$2"
    local CPU="${3:-256}"
    local MEMORY="${4:-512}"
    aws ecs register-task-definition \
        --family "$FAMILY" \
        --execution-role-arn "$EXEC_ROLE_ARN" \
        --task-role-arn "$TASK_ROLE_ARN" \
        --network-mode awsvpc \
        --requires-compatibilities FARGATE \
        --cpu "$CPU" \
        --memory "$MEMORY" \
        --container-definitions "$CONTAINER_DEF" \
        --region "$AWS_REGION" > /dev/null
    ok "Task definition registered: $FAMILY"
}

LOG_OPT_BASE="\"logConfiguration\":{\"logDriver\":\"awslogs\",\"options\":{\"awslogs-region\":\"${AWS_REGION}\",\"awslogs-stream-prefix\":\"ecs\"}}"

# ── api-gateway ───────────────────────────────────────────────────────────────
register_task "api-gateway" "[{
    \"name\": \"api-gateway\",
    \"image\": \"${ECR_REGISTRY}/ecommerce/api-gateway:${IMAGE_TAG}\",
    \"portMappings\": [{\"containerPort\": 8080, \"protocol\": \"tcp\"}],
    \"environment\": [
        {\"name\": \"JWT_SECRET\", \"value\": \"${JWT_SECRET}\"},
        {\"name\": \"ORDER_SERVICE_URL\",    \"value\": \"http://order-service.${APP_NAME}.local:8081\"},
        {\"name\": \"INVENTORY_SERVICE_URL\",\"value\": \"http://inventory-service.${APP_NAME}.local:8082\"},
        {\"name\": \"PAYMENT_SERVICE_URL\",  \"value\": \"http://payment-service.${APP_NAME}.local:8083\"},
        {\"name\": \"BILLING_SERVICE_URL\",  \"value\": \"http://billing-service.${APP_NAME}.local:8084\"},
        {\"name\": \"NOTIFICATION_SERVICE_URL\", \"value\": \"http://notification-service.${APP_NAME}.local:8085\"}
    ],
    ${LOG_OPT_BASE//awslogs-stream-prefix/awslogs-group\": \"/ecs\/${APP_NAME}\/api-gateway\", \"awslogs-stream-prefix},
    \"essential\": true
}]" 512 1024

# ── order-service ─────────────────────────────────────────────────────────────
register_task "order-service" "[{
    \"name\": \"order-service\",
    \"image\": \"${ECR_REGISTRY}/ecommerce/order-service:${IMAGE_TAG}\",
    \"portMappings\": [{\"containerPort\": 8081, \"protocol\": \"tcp\"}],
    \"environment\": [
        {\"name\": \"SPRING_DATASOURCE_URL\",      \"value\": \"jdbc:postgresql://${ORDER_DB_HOST}:5432/orderdb\"},
        {\"name\": \"SPRING_DATASOURCE_USERNAME\",  \"value\": \"postgres\"},
        {\"name\": \"SPRING_DATASOURCE_PASSWORD\",  \"value\": \"${DB_PASSWORD}\"},
        {\"name\": \"SPRING_KAFKA_BOOTSTRAP_SERVERS\", \"value\": \"${MSK_BOOTSTRAP}\"}
    ],
    \"logConfiguration\": {\"logDriver\": \"awslogs\", \"options\": {
        \"awslogs-group\": \"/ecs/${APP_NAME}/order-service\",
        \"awslogs-region\": \"${AWS_REGION}\",
        \"awslogs-stream-prefix\": \"ecs\"
    }},
    \"essential\": true
}]" 256 512

# ── inventory-service ─────────────────────────────────────────────────────────
register_task "inventory-service" "[{
    \"name\": \"inventory-service\",
    \"image\": \"${ECR_REGISTRY}/ecommerce/inventory-service:${IMAGE_TAG}\",
    \"portMappings\": [{\"containerPort\": 8082, \"protocol\": \"tcp\"}],
    \"environment\": [
        {\"name\": \"SPRING_DATASOURCE_URL\",      \"value\": \"jdbc:postgresql://${INVENTORY_DB_HOST}:5432/inventorydb\"},
        {\"name\": \"SPRING_DATASOURCE_USERNAME\",  \"value\": \"postgres\"},
        {\"name\": \"SPRING_DATASOURCE_PASSWORD\",  \"value\": \"${DB_PASSWORD}\"},
        {\"name\": \"SPRING_KAFKA_BOOTSTRAP_SERVERS\", \"value\": \"${MSK_BOOTSTRAP}\"}
    ],
    \"logConfiguration\": {\"logDriver\": \"awslogs\", \"options\": {
        \"awslogs-group\": \"/ecs/${APP_NAME}/inventory-service\",
        \"awslogs-region\": \"${AWS_REGION}\",
        \"awslogs-stream-prefix\": \"ecs\"
    }},
    \"essential\": true
}]" 256 512

# ── payment-service ───────────────────────────────────────────────────────────
register_task "payment-service" "[{
    \"name\": \"payment-service\",
    \"image\": \"${ECR_REGISTRY}/ecommerce/payment-service:${IMAGE_TAG}\",
    \"portMappings\": [{\"containerPort\": 8083, \"protocol\": \"tcp\"}],
    \"environment\": [
        {\"name\": \"SPRING_DATASOURCE_URL\",      \"value\": \"jdbc:postgresql://${PAYMENT_DB_HOST}:5432/paymentdb\"},
        {\"name\": \"SPRING_DATASOURCE_USERNAME\",  \"value\": \"postgres\"},
        {\"name\": \"SPRING_DATASOURCE_PASSWORD\",  \"value\": \"${DB_PASSWORD}\"},
        {\"name\": \"SPRING_KAFKA_BOOTSTRAP_SERVERS\", \"value\": \"${MSK_BOOTSTRAP}\"}
    ],
    \"logConfiguration\": {\"logDriver\": \"awslogs\", \"options\": {
        \"awslogs-group\": \"/ecs/${APP_NAME}/payment-service\",
        \"awslogs-region\": \"${AWS_REGION}\",
        \"awslogs-stream-prefix\": \"ecs\"
    }},
    \"essential\": true
}]" 256 512

# ── billing-service ───────────────────────────────────────────────────────────
register_task "billing-service" "[{
    \"name\": \"billing-service\",
    \"image\": \"${ECR_REGISTRY}/ecommerce/billing-service:${IMAGE_TAG}\",
    \"portMappings\": [{\"containerPort\": 8084, \"protocol\": \"tcp\"}],
    \"environment\": [
        {\"name\": \"SPRING_DATASOURCE_URL\",      \"value\": \"jdbc:postgresql://${BILLING_DB_HOST}:5432/billingdb\"},
        {\"name\": \"SPRING_DATASOURCE_USERNAME\",  \"value\": \"postgres\"},
        {\"name\": \"SPRING_DATASOURCE_PASSWORD\",  \"value\": \"${DB_PASSWORD}\"},
        {\"name\": \"SPRING_KAFKA_BOOTSTRAP_SERVERS\", \"value\": \"${MSK_BOOTSTRAP}\"}
    ],
    \"logConfiguration\": {\"logDriver\": \"awslogs\", \"options\": {
        \"awslogs-group\": \"/ecs/${APP_NAME}/billing-service\",
        \"awslogs-region\": \"${AWS_REGION}\",
        \"awslogs-stream-prefix\": \"ecs\"
    }},
    \"essential\": true
}]" 256 512

# ── notification-service ──────────────────────────────────────────────────────
register_task "notification-service" "[{
    \"name\": \"notification-service\",
    \"image\": \"${ECR_REGISTRY}/ecommerce/notification-service:${IMAGE_TAG}\",
    \"portMappings\": [{\"containerPort\": 8085, \"protocol\": \"tcp\"}],
    \"environment\": [
        {\"name\": \"SPRING_KAFKA_BOOTSTRAP_SERVERS\", \"value\": \"${MSK_BOOTSTRAP}\"},
        {\"name\": \"SPRING_MAIL_HOST\",     \"value\": \"smtp.gmail.com\"},
        {\"name\": \"SPRING_MAIL_PORT\",     \"value\": \"587\"},
        {\"name\": \"SPRING_MAIL_USERNAME\", \"value\": \"${MAIL_USERNAME:-changeme}\"},
        {\"name\": \"SPRING_MAIL_PASSWORD\", \"value\": \"${MAIL_PASSWORD:-changeme}\"},
        {\"name\": \"MAIL_FROM\",            \"value\": \"noreply@ecommerce.com\"}
    ],
    \"logConfiguration\": {\"logDriver\": \"awslogs\", \"options\": {
        \"awslogs-group\": \"/ecs/${APP_NAME}/notification-service\",
        \"awslogs-region\": \"${AWS_REGION}\",
        \"awslogs-stream-prefix\": \"ecs\"
    }},
    \"essential\": true
}]" 256 512

fi # end STEP 11
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 12 — ECS SERVICES
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 12 — ECS Services"
if should_run_step 12; then

PRIVATE_SUBNETS="${PRIVATE_SUBNET_1},${PRIVATE_SUBNET_2}"

create_service() {
    local SVC_NAME="$1"
    local FAMILY="$2"
    local TG_ARN="$3"
    local CONTAINER_PORT="$4"
    local DESIRED="${5:-1}"

    info "Creating ECS service: ${SVC_NAME}..."
    aws ecs create-service \
        --cluster "${APP_NAME}-cluster" \
        --service-name "$SVC_NAME" \
        --task-definition "$FAMILY" \
        --desired-count "$DESIRED" \
        --launch-type FARGATE \
        --network-configuration "awsvpcConfiguration={
            subnets=[${PRIVATE_SUBNETS}],
            securityGroups=[${ECS_SG}],
            assignPublicIp=DISABLED
        }" \
        --load-balancers "targetGroupArn=${TG_ARN},containerName=${SVC_NAME},containerPort=${CONTAINER_PORT}" \
        --health-check-grace-period-seconds 120 \
        --deployment-configuration "minimumHealthyPercent=50,maximumPercent=200" \
        --enable-execute-command \
        --region "$AWS_REGION" > /dev/null
    ok "Service created: $SVC_NAME"
}

# Deploy backend services first so they are ready when the gateway starts
create_service "order-service"        "order-service"        "$TG_ORDER"        8081
create_service "inventory-service"    "inventory-service"    "$TG_INVENTORY"    8082
create_service "payment-service"      "payment-service"      "$TG_PAYMENT"      8083
create_service "billing-service"      "billing-service"      "$TG_BILLING"      8084
create_service "notification-service" "notification-service" "$TG_NOTIFICATION" 8085
create_service "api-gateway"          "api-gateway"          "$TG_GATEWAY"      8080

# ─── Auto Scaling for api-gateway ─────────────────────────────────────────────
info "Configuring Auto Scaling for api-gateway..."
aws application-autoscaling register-scalable-target \
    --service-namespace ecs \
    --resource-id "service/${APP_NAME}-cluster/api-gateway" \
    --scalable-dimension ecs:service:DesiredCount \
    --min-capacity 1 --max-capacity 4 \
    --region "$AWS_REGION"

aws application-autoscaling put-scaling-policy \
    --service-namespace ecs \
    --resource-id "service/${APP_NAME}-cluster/api-gateway" \
    --scalable-dimension ecs:service:DesiredCount \
    --policy-name "${APP_NAME}-gateway-cpu-scaling" \
    --policy-type TargetTrackingScaling \
    --target-tracking-scaling-policy-configuration '{
        "TargetValue": 70.0,
        "PredefinedMetricSpecification": {"PredefinedMetricType": "ECSServiceAverageCPUUtilization"},
        "ScaleInCooldown": 300,
        "ScaleOutCooldown": 60
    }' \
    --region "$AWS_REGION" > /dev/null
ok "Auto Scaling policy set for api-gateway (scale out at 70% CPU)."

fi # end STEP 12
# ═══════════════════════════════════════════════════════════════════════════════
# STEP 13 — SUMMARY
# ═══════════════════════════════════════════════════════════════════════════════
step "STEP 13 — Deployment Summary"
if should_run_step 13; then

echo ""
echo -e "${GREEN}${BOLD}  ╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}${BOLD}  ║           Deployment Complete!                      ║${NC}"
echo -e "${GREEN}${BOLD}  ╚══════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "${BOLD}  VPC ID              :${NC} $VPC_ID"
echo -e "${BOLD}  ECS Cluster         :${NC} ${APP_NAME}-cluster"
echo -e "${BOLD}  ALB DNS             :${NC} http://${ALB_DNS}"
echo -e "${BOLD}  Swagger UI          :${NC} http://${ALB_DNS}/swagger-ui.html"
echo -e "${BOLD}  MSK Bootstrap       :${NC} $MSK_BOOTSTRAP"
echo ""
echo -e "${BOLD}  RDS Endpoints:${NC}"
echo -e "    order-db     : $ORDER_DB_HOST"
echo -e "    inventory-db : $INVENTORY_DB_HOST"
echo -e "    payment-db   : $PAYMENT_DB_HOST"
echo -e "    billing-db   : $BILLING_DB_HOST"
echo ""
echo -e "${BOLD}  ECR Registry        :${NC} $ECR_REGISTRY"
echo -e "${BOLD}  Image Tag           :${NC} $IMAGE_TAG"
echo ""
echo -e "${BOLD}  API Routes:${NC}"
echo -e "    GET/POST  http://${ALB_DNS}/api/orders/**"
echo -e "    POST      http://${ALB_DNS}/api/inventory/stock"
echo -e "    GET       http://${ALB_DNS}/api/payments/order/{id}"
echo -e "    GET       http://${ALB_DNS}/api/billing/invoices/**"
echo ""
echo -e "${YELLOW}  Next steps:${NC}"
echo -e "    1. Point your domain DNS CNAME → ${ALB_DNS}"
echo -e "    2. Add an HTTPS listener with an ACM certificate to the ALB"
echo -e "    3. Update MAIL_USERNAME / MAIL_PASSWORD in Secrets Manager"
echo -e "    4. Enable RDS Multi-AZ for production resilience"
echo -e "    5. Set up CodePipeline for CI/CD (see README)"
echo ""

fi # end STEP 13
