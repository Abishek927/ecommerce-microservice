#!/usr/bin/env bash
# ─── Ecommerce Microservices - Deploy to Kubernetes ───────────────────────────
set -euo pipefail

CYAN='\033[0;36m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; RED='\033[0;31m'
BOLD='\033[1m'; NC='\033[0m'
step()    { echo -e "${YELLOW}[*] $1${NC}"; }
ok()      { echo -e "${GREEN}[OK] $1${NC}"; }
fail()    { echo -e "${RED}[ERROR] $1${NC}" >&2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="ecommerce"

# ─── Options ──────────────────────────────────────────────────────────────────
ECR_REGISTRY=""
IMAGE_TAG="latest"
LOAD_MINIKUBE=false
LOAD_KIND=false
KIND_CLUSTER="kind"

usage() {
    echo -e "${BOLD}Usage:${NC} ./deploy.sh [options]"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    echo "  --registry <ecr-uri>   Use a remote registry, e.g."
    echo "                         123456789012.dkr.ecr.us-east-1.amazonaws.com"
    echo "  --tag <tag>            Image tag (default: latest)"
    echo "  --load-minikube        Load locally-built images into minikube"
    echo "  --load-kind            Load locally-built images into kind"
    echo "  --kind-cluster <name>  kind cluster name (default: kind)"
    echo "  --help                 Show this help"
    echo ""
    echo -e "${BOLD}Examples:${NC}"
    echo "  ./deploy.sh                                   # local images (minikube/kind/docker-desktop)"
    echo "  ./deploy.sh --load-kind                       # load local images into kind then deploy"
    echo "  ./deploy.sh --load-kind --kind-cluster dev    # custom kind cluster name"
    echo "  ./deploy.sh --load-minikube                   # load local images then deploy"
    echo "  ./deploy.sh --registry 123456789012.dkr.ecr.us-east-1.amazonaws.com --tag v1.0.0"
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --registry)     ECR_REGISTRY="$2"; shift 2 ;;
        --tag)          IMAGE_TAG="$2";    shift 2 ;;
        --load-minikube) LOAD_MINIKUBE=true; shift ;;
        --load-kind)    LOAD_KIND=true;    shift ;;
        --kind-cluster) KIND_CLUSTER="$2"; shift 2 ;;
        --help|-h)      usage ;;
        *) fail "Unknown option: $1"; usage ;;
    esac
done

SERVICES=(api-gateway order-service inventory-service payment-service billing-service notification-service)

# ─── Pre-flight ───────────────────────────────────────────────────────────────
command -v kubectl >/dev/null || { fail "kubectl not found"; exit 1; }
kubectl cluster-info >/dev/null 2>&1 || { fail "No reachable Kubernetes cluster (check kubeconfig)"; exit 1; }
ok "Connected to cluster: $(kubectl config current-context)"

# ─── Optionally load local images into minikube ───────────────────────────────
if [[ "$LOAD_MINIKUBE" == true ]]; then
    command -v minikube >/dev/null || { fail "minikube not found"; exit 1; }
    for s in "${SERVICES[@]}"; do
        step "Loading ${s}:${IMAGE_TAG} into minikube..."
        minikube image load "${s}:${IMAGE_TAG}"
    done
    ok "Local images loaded into minikube."
fi

# ─── Optionally load local images into kind ───────────────────────────────────
if [[ "$LOAD_KIND" == true ]]; then
    command -v kind >/dev/null || { fail "kind not found"; exit 1; }
    for s in "${SERVICES[@]}"; do
        step "Loading ${s}:${IMAGE_TAG} into kind cluster '${KIND_CLUSTER}'..."
        kind load docker-image "${s}:${IMAGE_TAG}" --name "$KIND_CLUSTER"
    done
    ok "Local images loaded into kind."
fi

# ─── Apply manifests ──────────────────────────────────────────────────────────
step "Applying manifests with kustomize..."
if [[ -n "$ECR_REGISTRY" ]]; then
    TMP="$(mktemp)"
    trap 'rm -f "$TMP"' EXIT
    kubectl kustomize "$SCRIPT_DIR" > "$TMP"
    # Rewrite plain image names to the remote registry.
    for s in "${SERVICES[@]}"; do
        sed -i.bak -E "s#( image: )${s}:[A-Za-z0-9._-]+#\1${ECR_REGISTRY}/ecommerce/${s}:${IMAGE_TAG}#g" "$TMP"
    done
    rm -f "${TMP}.bak"
    kubectl apply -f "$TMP"
else
    kubectl apply -k "$SCRIPT_DIR"
fi
ok "Manifests applied."

# ─── Wait for rollouts ────────────────────────────────────────────────────────
step "Waiting for core infrastructure..."
kubectl -n "$NAMESPACE" rollout status statefulset/zookeeper --timeout=180s || true
kubectl -n "$NAMESPACE" rollout status statefulset/kafka --timeout=240s || true

step "Waiting for microservices..."
for s in "${SERVICES[@]}"; do
    kubectl -n "$NAMESPACE" rollout status "deployment/${s}" --timeout=240s || true
done

ok "Deployment complete."
echo ""
step "Pods:"
kubectl -n "$NAMESPACE" get pods
echo ""
step "Access the API gateway:"
echo "  kubectl -n ${NAMESPACE} port-forward svc/api-gateway 8080:80"
echo "  kubectl -n ${NAMESPACE} port-forward svc/grafana 3000:3000"
