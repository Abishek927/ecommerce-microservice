#!/usr/bin/env bash
set -euo pipefail

CYAN='\033[0;36m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; RED='\033[0;31m'
BOLD='\033[1m'; NC='\033[0m'

step() { echo -e "\n${CYAN}${BOLD}=== $1 ===${NC}"; }
info() { echo -e "${YELLOW}[*] $1${NC}"; }
ok()   { echo -e "${GREEN}[OK] $1${NC}"; }
warn() { echo -e "${YELLOW}[WARN] $1${NC}"; }
fail() { echo -e "${RED}[ERROR] $1${NC}" >&2; exit 1; }

AWS_REGION=""
APP_NAME="ecommerce"
AWS_ACCOUNT_ID=""
FORCE=false
CUSTOM_VPC_ID=""

usage() {
  echo "Usage: ./destroy-aws.sh --region <region> [--app-name <name>] [--account-id <id>] [--vpc-id <id>] [--force]"
  echo ""
  echo "Required:"
  echo "  --region <region>          AWS region, e.g. us-east-1"
  echo ""
  echo "Optional:"
  echo "  --app-name <name>          Resource prefix (default: ecommerce)"
  echo "  --account-id <id>          12-digit account id (used for cleanup checks)"
  echo "  --vpc-id <id>              Target a specific VPC instead of looking up by tag"
  echo "  --force                    Skip confirmation prompt"
  echo "  --help                     Show help"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --region) AWS_REGION="$2"; shift 2 ;;
    --app-name) APP_NAME="$2"; shift 2 ;;
    --account-id) AWS_ACCOUNT_ID="$2"; shift 2 ;;
    --vpc-id) CUSTOM_VPC_ID="$2"; shift 2 ;;
    --force) FORCE=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *) fail "Unknown option: $1" ;;
  esac
done

[[ -z "$AWS_REGION" ]] && fail "--region is required"
command -v aws >/dev/null 2>&1 || fail "aws CLI not found"

if [[ -z "$AWS_ACCOUNT_ID" ]]; then
  AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text --region "$AWS_REGION")
fi

if [[ "$FORCE" != true ]]; then
  echo -e "${RED}${BOLD}This will delete AWS resources for prefix '${APP_NAME}' in region '${AWS_REGION}'.${NC}"
  read -r -p "Type DELETE to continue: " CONFIRM
  [[ "$CONFIRM" == "DELETE" ]] || fail "Aborted by user"
fi

CLUSTER_NAME="${APP_NAME}-cluster"
ALB_NAME="${APP_NAME}-alb"
DB_SUBNET_GROUP="${APP_NAME}-db-subnet-group"
VPC_NAME="${APP_NAME}-vpc"
IGW_NAME="${APP_NAME}-igw"
NAT_NAME="${APP_NAME}-nat"

EXEC_ROLE_NAME="${APP_NAME}-ecs-execution-role"
TASK_ROLE_NAME="${APP_NAME}-ecs-task-role"

SERVICES=(api-gateway order-service inventory-service payment-service billing-service notification-service)
DBS=(order-db inventory-db payment-db billing-db)

find_vpc_id() {
  if [[ -n "$CUSTOM_VPC_ID" ]]; then
    echo "$CUSTOM_VPC_ID"
    return
  fi
  # Strategy 1: lookup by Name tag
  local found
  found=$(aws ec2 describe-vpcs \
    --filters "Name=tag:Name,Values=${VPC_NAME}" \
    --region "$AWS_REGION" \
    --query "Vpcs[0].VpcId" \
    --output text 2>/dev/null || true)
  [[ "$found" == "None" ]] && found=""
  if [[ -n "$found" ]]; then echo "$found"; return; fi
  # Strategy 2: find VPC via a named security group
  found=$(aws ec2 describe-security-groups \
    --filters "Name=group-name,Values=${APP_NAME}-msk-sg" \
    --region "$AWS_REGION" \
    --query "SecurityGroups[0].VpcId" \
    --output text 2>/dev/null || true)
  [[ "$found" == "None" ]] && found=""
  if [[ -n "$found" ]]; then echo "$found"; return; fi
  # Strategy 3: find VPC via the RDS DB subnet group
  found=$(aws rds describe-db-subnet-groups \
    --db-subnet-group-name "${APP_NAME}-db-subnet-group" \
    --region "$AWS_REGION" \
    --query "DBSubnetGroups[0].VpcId" \
    --output text 2>/dev/null || true)
  [[ "$found" == "None" ]] && found=""
  echo "$found"
}

safe_delete() {
  "$@" >/dev/null 2>&1 || true
}

step "1) ECS services and cluster"
CLUSTER_ARN=$(aws ecs describe-clusters --clusters "$CLUSTER_NAME" --region "$AWS_REGION" --query "clusters[0].clusterArn" --output text 2>/dev/null || true)
if [[ -n "$CLUSTER_ARN" && "$CLUSTER_ARN" != "None" ]]; then
  for SVC in "${SERVICES[@]}"; do
    info "Deleting ECS service: $SVC"
    safe_delete aws ecs update-service --cluster "$CLUSTER_NAME" --service "$SVC" --desired-count 0 --region "$AWS_REGION"
    safe_delete aws ecs delete-service --cluster "$CLUSTER_NAME" --service "$SVC" --force --region "$AWS_REGION"
  done

  info "Deregistering autoscaling for api-gateway"
  safe_delete aws application-autoscaling delete-scaling-policy \
    --service-namespace ecs \
    --resource-id "service/${CLUSTER_NAME}/api-gateway" \
    --scalable-dimension ecs:service:DesiredCount \
    --policy-name "${APP_NAME}-gateway-cpu-scaling" \
    --region "$AWS_REGION"
  safe_delete aws application-autoscaling deregister-scalable-target \
    --service-namespace ecs \
    --resource-id "service/${CLUSTER_NAME}/api-gateway" \
    --scalable-dimension ecs:service:DesiredCount \
    --region "$AWS_REGION"

  info "Deleting ECS cluster"
  safe_delete aws ecs delete-cluster --cluster "$CLUSTER_NAME" --region "$AWS_REGION"
  ok "ECS cleanup requested"
else
  warn "ECS cluster not found: $CLUSTER_NAME"
fi

step "2) ALB, listeners, rules, target groups"
ALB_ARN=$(aws elbv2 describe-load-balancers --names "$ALB_NAME" --region "$AWS_REGION" --query "LoadBalancers[0].LoadBalancerArn" --output text 2>/dev/null || true)
if [[ -n "$ALB_ARN" && "$ALB_ARN" != "None" ]]; then
  LISTENER_ARNS=$(aws elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --region "$AWS_REGION" --query "Listeners[].ListenerArn" --output text 2>/dev/null || true)
  for L in $LISTENER_ARNS; do
    RULE_ARNS=$(aws elbv2 describe-rules --listener-arn "$L" --region "$AWS_REGION" --query "Rules[?IsDefault==\`false\`].RuleArn" --output text 2>/dev/null || true)
    for R in $RULE_ARNS; do
      info "Deleting ALB rule: $R"
      safe_delete aws elbv2 delete-rule --rule-arn "$R" --region "$AWS_REGION"
    done
    info "Deleting listener: $L"
    safe_delete aws elbv2 delete-listener --listener-arn "$L" --region "$AWS_REGION"
  done

  info "Deleting ALB: $ALB_NAME"
  safe_delete aws elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN" --region "$AWS_REGION"
  info "Waiting for ALB to delete"
  safe_delete aws elbv2 wait load-balancers-deleted --load-balancer-arns "$ALB_ARN" --region "$AWS_REGION"
else
  warn "ALB not found: $ALB_NAME"
fi

TG_ARNS=$(aws elbv2 describe-target-groups --region "$AWS_REGION" --query "TargetGroups[?starts_with(TargetGroupName, '${APP_NAME}-')].TargetGroupArn" --output text 2>/dev/null || true)
for TG in $TG_ARNS; do
  info "Deleting target group: $TG"
  safe_delete aws elbv2 delete-target-group --target-group-arn "$TG" --region "$AWS_REGION"
done

step "3) ECS task definitions"
for FAMILY in "${SERVICES[@]}"; do
  TD_ARNS=$(aws ecs list-task-definitions --family-prefix "$FAMILY" --status ACTIVE --region "$AWS_REGION" --query "taskDefinitionArns[]" --output text 2>/dev/null || true)
  for TD in $TD_ARNS; do
    info "Deregistering task definition: $TD"
    safe_delete aws ecs deregister-task-definition --task-definition "$TD" --region "$AWS_REGION"
  done
done

step "4) RDS instances"
for DB in "${DBS[@]}"; do
  DB_ID="${APP_NAME}-${DB}"
  if aws rds describe-db-instances --db-instance-identifier "$DB_ID" --region "$AWS_REGION" >/dev/null 2>&1; then
    info "Disabling deletion protection for: $DB_ID"
    safe_delete aws rds modify-db-instance \
      --db-instance-identifier "$DB_ID" \
      --no-deletion-protection \
      --apply-immediately \
      --region "$AWS_REGION"

    info "Deleting RDS instance: $DB_ID"
    safe_delete aws rds delete-db-instance \
      --db-instance-identifier "$DB_ID" \
      --skip-final-snapshot \
      --delete-automated-backups \
      --region "$AWS_REGION"
  else
    warn "RDS instance not found: $DB_ID"
  fi
done

for DB in "${DBS[@]}"; do
  DB_ID="${APP_NAME}-${DB}"
  if aws rds describe-db-instances --db-instance-identifier "$DB_ID" --region "$AWS_REGION" >/dev/null 2>&1; then
    info "Waiting for RDS delete: $DB_ID"
    safe_delete aws rds wait db-instance-deleted --db-instance-identifier "$DB_ID" --region "$AWS_REGION"
  fi
done

info "Deleting RDS subnet group: $DB_SUBNET_GROUP"
safe_delete aws rds delete-db-subnet-group --db-subnet-group-name "$DB_SUBNET_GROUP" --region "$AWS_REGION"

step "5) MSK cluster and configuration"
MSK_CLUSTER_ARN=$(aws kafka list-clusters-v2 --region "$AWS_REGION" --query "ClusterInfoList[?ClusterName=='${APP_NAME}-kafka'].ClusterArn" --output text 2>/dev/null || true)
if [[ -n "$MSK_CLUSTER_ARN" && "$MSK_CLUSTER_ARN" != "None" ]]; then
  info "Deleting MSK cluster: $MSK_CLUSTER_ARN"
  safe_delete aws kafka delete-cluster --cluster-arn "$MSK_CLUSTER_ARN" --region "$AWS_REGION"
else
  warn "MSK cluster not found: ${APP_NAME}-kafka"
fi

MSK_CONFIG_ARNS=$(aws kafka list-configurations --region "$AWS_REGION" --query "Configurations[?starts_with(Name, '${APP_NAME}-')].Arn" --output text 2>/dev/null || true)
for C in $MSK_CONFIG_ARNS; do
  REV=$(aws kafka describe-configuration --arn "$C" --region "$AWS_REGION" --query "LatestRevision.Revision" --output text 2>/dev/null || true)
  info "Deleting MSK configuration: $C"
  safe_delete aws kafka delete-configuration --arn "$C" --revision "$REV" --region "$AWS_REGION"
done

step "6) ECR repositories"
ECR_REPOS=$(aws ecr describe-repositories --region "$AWS_REGION" --query "repositories[?starts_with(repositoryName, '${APP_NAME}/')].repositoryName" --output text 2>/dev/null || true)
for REPO in $ECR_REPOS; do
  info "Deleting ECR repo: $REPO"
  safe_delete aws ecr delete-repository --repository-name "$REPO" --force --region "$AWS_REGION"
done

step "7) Secrets Manager"
for SECRET in "/${APP_NAME}/db/password" "/${APP_NAME}/jwt/secret" "/${APP_NAME}/mail/username" "/${APP_NAME}/mail/password"; do
  info "Deleting secret: $SECRET"
  safe_delete aws secretsmanager delete-secret --secret-id "$SECRET" --force-delete-without-recovery --region "$AWS_REGION"
done

step "8) CloudWatch log groups"
for SVC in "${SERVICES[@]}"; do
  LG="/ecs/${APP_NAME}/${SVC}"
  info "Deleting log group: $LG"
  safe_delete aws logs delete-log-group --log-group-name "$LG" --region "$AWS_REGION"
done

step "9) IAM roles"
for ROLE in "$EXEC_ROLE_NAME" "$TASK_ROLE_NAME"; do
  if aws iam get-role --role-name "$ROLE" >/dev/null 2>&1; then
    ATTACHED=$(aws iam list-attached-role-policies --role-name "$ROLE" --query "AttachedPolicies[].PolicyArn" --output text 2>/dev/null || true)
    for P in $ATTACHED; do
      info "Detaching policy from $ROLE: $P"
      safe_delete aws iam detach-role-policy --role-name "$ROLE" --policy-arn "$P"
    done

    INLINE=$(aws iam list-role-policies --role-name "$ROLE" --query "PolicyNames[]" --output text 2>/dev/null || true)
    for IP in $INLINE; do
      info "Deleting inline policy from $ROLE: $IP"
      safe_delete aws iam delete-role-policy --role-name "$ROLE" --policy-name "$IP"
    done

    info "Deleting IAM role: $ROLE"
    safe_delete aws iam delete-role --role-name "$ROLE"
  else
    warn "IAM role not found: $ROLE"
  fi
done

step "10) Security groups and network"
VPC_ID=$(find_vpc_id)
if [[ -z "$VPC_ID" || "$VPC_ID" == "None" ]]; then
  warn "VPC not found by tag Name=${VPC_NAME}; skipping network cleanup"
else
  info "Cleaning resources in VPC: $VPC_ID"

  # Delete SGs by known names
  for SG_NAME in "${APP_NAME}-alb-sg" "${APP_NAME}-ecs-sg" "${APP_NAME}-rds-sg" "${APP_NAME}-msk-sg"; do
    SG_ID=$(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=${VPC_ID}" "Name=group-name,Values=${SG_NAME}" --region "$AWS_REGION" --query "SecurityGroups[0].GroupId" --output text 2>/dev/null || true)
    if [[ -n "$SG_ID" && "$SG_ID" != "None" ]]; then
      info "Deleting security group: $SG_NAME ($SG_ID)"
      safe_delete aws ec2 delete-security-group --group-id "$SG_ID" --region "$AWS_REGION"
    fi
  done

  # NAT gateway and EIP
  NAT_ID=$(aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${NAT_NAME}" --region "$AWS_REGION" --query "NatGateways[0].NatGatewayId" --output text 2>/dev/null || true)
  if [[ -n "$NAT_ID" && "$NAT_ID" != "None" ]]; then
    info "Deleting NAT gateway: $NAT_ID"
    safe_delete aws ec2 delete-nat-gateway --nat-gateway-id "$NAT_ID" --region "$AWS_REGION"
  fi

  # Route tables (non-main)
  RTS=$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=${VPC_ID}" --region "$AWS_REGION" --query "RouteTables[?Associations[?Main!=\`true\`]].RouteTableId" --output text 2>/dev/null || true)
  for RT in $RTS; do
    ASSOCS=$(aws ec2 describe-route-tables --route-table-ids "$RT" --region "$AWS_REGION" --query "RouteTables[0].Associations[?Main==\`false\`].RouteTableAssociationId" --output text 2>/dev/null || true)
    for A in $ASSOCS; do
      info "Disassociating route table: $A"
      safe_delete aws ec2 disassociate-route-table --association-id "$A" --region "$AWS_REGION"
    done
    info "Deleting route table: $RT"
    safe_delete aws ec2 delete-route-table --route-table-id "$RT" --region "$AWS_REGION"
  done

  # Internet gateway detach/delete
  IGW_ID=$(aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${IGW_NAME}" --region "$AWS_REGION" --query "InternetGateways[0].InternetGatewayId" --output text 2>/dev/null || true)
  if [[ -n "$IGW_ID" && "$IGW_ID" != "None" ]]; then
    info "Detaching and deleting IGW: $IGW_ID"
    safe_delete aws ec2 detach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" --region "$AWS_REGION"
    safe_delete aws ec2 delete-internet-gateway --internet-gateway-id "$IGW_ID" --region "$AWS_REGION"
  fi

  # Subnets
  SUBNETS=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=${VPC_ID}" --region "$AWS_REGION" --query "Subnets[].SubnetId" --output text 2>/dev/null || true)
  for S in $SUBNETS; do
    info "Deleting subnet: $S"
    safe_delete aws ec2 delete-subnet --subnet-id "$S" --region "$AWS_REGION"
  done

  # Release elastic IPs tagged for this app NAT
  EIPS=$(aws ec2 describe-addresses --region "$AWS_REGION" --query "Addresses[?Tags[?Key=='Name' && Value=='${NAT_NAME}']].AllocationId" --output text 2>/dev/null || true)
  for E in $EIPS; do
    info "Releasing Elastic IP allocation: $E"
    safe_delete aws ec2 release-address --allocation-id "$E" --region "$AWS_REGION"
  done

  info "Deleting VPC: $VPC_ID"
  safe_delete aws ec2 delete-vpc --vpc-id "$VPC_ID" --region "$AWS_REGION"
fi

step "11) Done"
ok "Delete operations requested. Some services (MSK/NAT) can take additional time to fully disappear."
ok "Re-run this script safely if anything remains; it is best-effort and idempotent."
