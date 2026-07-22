#!/usr/bin/env bash
set -euo pipefail

REGION="${1:-}"
ACCOUNT_ID="${2:-}"
TAG="${3:-latest}"
PLATFORM="${4:-linux/amd64}"
PROFILE="${5:-}"

if [[ -z "$REGION" || -z "$ACCOUNT_ID" ]]; then
  echo "Usage: ./push-to-ecr-simple.sh <region> <account-id> [tag] [platform] [profile]"
  echo "Example: ./push-to-ecr-simple.sh us-east-1 123456789012 latest linux/amd64 default"
  exit 1
fi

command -v aws >/dev/null 2>&1 || { echo "ERROR: aws CLI not found in PATH"; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "ERROR: docker not found in PATH"; exit 1; }

AWS_ARGS=(--region "$REGION")
if [[ -n "$PROFILE" ]]; then
  AWS_ARGS+=(--profile "$PROFILE")
fi

if ! aws sts get-caller-identity "${AWS_ARGS[@]}" >/dev/null 2>&1; then
  echo "ERROR: AWS credentials are invalid or expired."
  echo "Fix one of these, then rerun:"
  if [[ -n "$PROFILE" ]]; then
    echo "  1) SSO: aws sso login --profile ${PROFILE}"
  else
    echo "  1) SSO: aws sso login --profile <profile>"
  fi
  echo "  2) Static keys: aws configure"
  echo "  3) Temporary creds: refresh AWS_SESSION_TOKEN"
  echo "Debug: aws configure list"
  exit 1
fi

SERVICES=(
  api-gateway
  order-service
  inventory-service
  payment-service
  billing-service
  notification-service
)

REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

echo "Logging in to ECR: ${REGISTRY}"
ECR_PASSWORD="$(aws ecr get-login-password "${AWS_ARGS[@]}" 2>/dev/null || true)"
if [[ -z "$ECR_PASSWORD" ]]; then
  echo "ERROR: Failed to get ECR login password. Check AWS auth and region/account values."
  exit 1
fi
echo "$ECR_PASSWORD" | docker login --username AWS --password-stdin "$REGISTRY"

for SERVICE in "${SERVICES[@]}"; do
  REPO="ecommerce/${SERVICE}"
  LOCAL_IMAGE="${SERVICE}:${TAG}"
  REMOTE_IMAGE="${REGISTRY}/ecommerce/${SERVICE}:${TAG}"

  echo "Checking repository: ${REPO}"
  if ! aws ecr describe-repositories --repository-names "$REPO" "${AWS_ARGS[@]}" >/dev/null 2>&1; then
    echo "Creating repository: ${REPO}"
    aws ecr create-repository --repository-name "$REPO" "${AWS_ARGS[@]}" >/dev/null
  fi

  echo "Building image: ${LOCAL_IMAGE}"
  docker build --platform "$PLATFORM" -t "$LOCAL_IMAGE" "./${SERVICE}"

  echo "Tagging image: ${REMOTE_IMAGE}"
  docker tag "$LOCAL_IMAGE" "$REMOTE_IMAGE"

  echo "Pushing image: ${REMOTE_IMAGE}"
  docker push "$REMOTE_IMAGE"
done

echo "Done. All images pushed to ECR."
