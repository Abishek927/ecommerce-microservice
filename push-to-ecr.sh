#!/usr/bin/env bash
# ─── Ecommerce Microservices - Push Docker Images to Amazon ECR ───────────────
set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
CYAN='\033[0;36m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; RED='\033[0;31m'
BOLD='\033[1m'; NC='\033[0m'

write_header()  {
    echo -e "\n${CYAN}${BOLD}============================================${NC}"
    echo -e "${CYAN}${BOLD}   Ecommerce Microservices - Push to ECR${NC}"
    echo -e "${CYAN}${BOLD}============================================${NC}\n"
}
write_step()    { echo -e "${YELLOW}[*] $1${NC}"; }
write_success() { echo -e "${GREEN}[OK] $1${NC}"; }
write_warn()    { echo -e "${YELLOW}[WARN] $1${NC}"; }
write_fail()    { echo -e "${RED}[ERROR] $1${NC}" >&2; }

# ─── Microservices ────────────────────────────────────────────────────────────
SERVICES=(
    api-gateway
    order-service
    inventory-service
    payment-service
    billing-service
    notification-service
)

# ─── Defaults ─────────────────────────────────────────────────────────────────
AWS_REGION=""
AWS_ACCOUNT_ID=""
IMAGE_TAG="latest"
BUILD=false
PLATFORM="linux/amd64"

usage() {
    write_header
    echo -e "${BOLD}Usage:${NC} ./push-to-ecr.sh [options]"
    echo ""
    echo -e "${BOLD}Required:${NC}"
    echo "  --region <region>       AWS region (e.g. us-east-1)"
    echo "  --account-id <id>       AWS account ID (12-digit number)"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    echo "  --tag <tag>             Image tag to use (default: latest)"
    echo "  --build                 Build all service images before pushing"
    echo "  --platform <platform>   Target platform (default: linux/amd64)"
    echo "  --help                  Show this help message"
    echo ""
    echo -e "${BOLD}Examples:${NC}"
    echo "  ./push-to-ecr.sh --region us-east-1 --account-id 123456789012"
    echo "  ./push-to-ecr.sh --region eu-west-1 --account-id 123456789012 --tag v1.0.0 --build"
    echo ""
    echo -e "${BOLD}Prerequisites:${NC}"
    echo "  - AWS CLI v2 installed and configured (aws configure)"
    echo "  - Docker installed and running"
    echo "  - IAM permissions: ecr:GetAuthorizationToken, ecr:CreateRepository,"
    echo "    ecr:BatchCheckLayerAvailability, ecr:PutImage, etc."
    exit 0
}

# ─── Argument Parsing ─────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case "$1" in
        --region)       AWS_REGION="$2";     shift 2 ;;
        --account-id)   AWS_ACCOUNT_ID="$2"; shift 2 ;;
        --tag)          IMAGE_TAG="$2";      shift 2 ;;
        --build)        BUILD=true;          shift   ;;
        --platform)     PLATFORM="$2";      shift 2 ;;
        --help|-h)      usage ;;
        *) write_fail "Unknown option: $1"; usage ;;
    esac
done

# ─── Validate Required Arguments ──────────────────────────────────────────────
if [[ -z "$AWS_REGION" || -z "$AWS_ACCOUNT_ID" ]]; then
    write_fail "Both --region and --account-id are required."
    echo ""
    usage
fi

if ! [[ "$AWS_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
    write_fail "AWS account ID must be a 12-digit number."
    exit 1
fi

ECR_REGISTRY="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

build_service_image() {
    local service="$1"
    local service_dir="${SCRIPT_DIR}/${service}"

    if [[ ! -d "$service_dir" ]]; then
        write_fail "Service directory not found: ${service_dir}"
        return 1
    fi
    if [[ ! -f "${service_dir}/Dockerfile" ]]; then
        write_fail "Dockerfile not found: ${service_dir}/Dockerfile"
        return 1
    fi

    write_step "Building ${service}:${IMAGE_TAG} (platform: ${PLATFORM})..."
    docker build \
        --platform "$PLATFORM" \
        --tag "${service}:${IMAGE_TAG}" \
        --file "${service_dir}/Dockerfile" \
        "$service_dir"
    write_success "Built: ${service}:${IMAGE_TAG}"
}

# ─── Dependency Checks ────────────────────────────────────────────────────────
write_header

write_step "Checking dependencies..."
for cmd in docker aws; do
    if ! command -v "$cmd" &>/dev/null; then
        write_fail "'$cmd' is not installed or not in PATH."
        exit 1
    fi
done
write_success "docker and aws CLI found."

write_step "Verifying AWS credentials..."
if ! aws sts get-caller-identity --region "$AWS_REGION" &>/dev/null; then
    write_fail "AWS credentials are not configured or are invalid."
    echo "  Run: aws configure"
    exit 1
fi
CALLER=$(aws sts get-caller-identity --region "$AWS_REGION" --query "Arn" --output text)
write_success "Authenticated as: ${CALLER}"

# ─── ECR Login ────────────────────────────────────────────────────────────────
write_step "Logging in to ECR registry: ${ECR_REGISTRY}..."
aws ecr get-login-password --region "$AWS_REGION" \
    | docker login --username AWS --password-stdin "$ECR_REGISTRY"
write_success "ECR login successful."

# ─── Ensure ECR Repositories Exist ───────────────────────────────────────────
write_step "Ensuring ECR repositories exist..."
for SERVICE in "${SERVICES[@]}"; do
    REPO_NAME="ecommerce/${SERVICE}"
    if aws ecr describe-repositories \
            --repository-names "$REPO_NAME" \
            --region "$AWS_REGION" &>/dev/null; then
        write_warn "Repository already exists: ${REPO_NAME}"
    else
        write_step "Creating repository: ${REPO_NAME}..."
        aws ecr create-repository \
            --repository-name "$REPO_NAME" \
            --region "$AWS_REGION" \
            --image-scanning-configuration scanOnPush=true \
            --encryption-configuration encryptionType=AES256 \
            --output table
        write_success "Created: ${REPO_NAME}"
    fi
done

# ─── Optionally Build Images ──────────────────────────────────────────────────
if [[ "$BUILD" == true ]]; then
    write_step "Building all service images (platform: ${PLATFORM})..."
    for SERVICE in "${SERVICES[@]}"; do
        if ! build_service_image "$SERVICE"; then
            exit 1
        fi
    done
fi

# ─── Tag and Push ─────────────────────────────────────────────────────────────
write_step "Tagging and pushing images to ECR..."
FAILED=()

for SERVICE in "${SERVICES[@]}"; do
    LOCAL_IMAGE="${SERVICE}:${IMAGE_TAG}"
    REMOTE_IMAGE="${ECR_REGISTRY}/ecommerce/${SERVICE}:${IMAGE_TAG}"

    # Verify the local image exists
    if ! docker image inspect "$LOCAL_IMAGE" &>/dev/null; then
        write_warn "Local image '${LOCAL_IMAGE}' not found. Building now..."
        if ! build_service_image "$SERVICE"; then
            write_warn "  Hint: run with --build, or build manually: docker build -t ${LOCAL_IMAGE} ./${SERVICE}"
            FAILED+=("$SERVICE")
            continue
        fi
    fi

    write_step "Tagging ${LOCAL_IMAGE} → ${REMOTE_IMAGE}..."
    docker tag "$LOCAL_IMAGE" "$REMOTE_IMAGE"

    write_step "Pushing ${REMOTE_IMAGE}..."
    if docker push "$REMOTE_IMAGE"; then
        write_success "Pushed: ${REMOTE_IMAGE}"
    else
        write_fail "Failed to push: ${REMOTE_IMAGE}"
        FAILED+=("$SERVICE")
    fi
done

# ─── Summary ──────────────────────────────────────────────────────────────────
echo ""
echo -e "${CYAN}${BOLD}============================================${NC}"
echo -e "${CYAN}${BOLD}   Summary${NC}"
echo -e "${CYAN}${BOLD}============================================${NC}"

TOTAL=${#SERVICES[@]}
PUSHED=$(( TOTAL - ${#FAILED[@]} ))

echo -e "  Pushed : ${GREEN}${BOLD}${PUSHED}/${TOTAL}${NC}"

if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo -e "  Failed : ${RED}${BOLD}${#FAILED[@]}${NC}"
    for F in "${FAILED[@]}"; do
        echo -e "           ${RED}- ${F}${NC}"
    done
    echo ""
    exit 1
else
    echo ""
    write_success "All ${TOTAL} images pushed successfully to ECR."
    echo ""
    echo -e "${BOLD}ECR Registry:${NC} ${ECR_REGISTRY}"
    echo -e "${BOLD}Image Tag   :${NC} ${IMAGE_TAG}"
    echo ""
    echo -e "${BOLD}Image URIs:${NC}"
    for SERVICE in "${SERVICES[@]}"; do
        echo "  ${ECR_REGISTRY}/ecommerce/${SERVICE}:${IMAGE_TAG}"
    done
fi
echo ""
