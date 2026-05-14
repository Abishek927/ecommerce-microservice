#!/usr/bin/env bash
# ─── Ecommerce Microservices - Ubuntu Server Start Script ────────────────────
set -euo pipefail

# ─── Colors ───────────────────────────────────────────────────────────────────
CYAN='\033[0;36m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'; RED='\033[0;31m'
BOLD='\033[1m'; NC='\033[0m'

write_header()  {
    echo -e "\n${CYAN}${BOLD}============================================${NC}"
    echo -e "${CYAN}${BOLD}   Ecommerce Microservices Platform${NC}"
    echo -e "${CYAN}${BOLD}   Ubuntu Server Startup Script${NC}"
    echo -e "${CYAN}${BOLD}============================================${NC}\n"
}
write_step()    { echo -e "${YELLOW}[*] $1${NC}"; }
write_success() { echo -e "${GREEN}[OK] $1${NC}"; }
write_warn()    { echo -e "${YELLOW}[WARN] $1${NC}"; }
write_fail()    { echo -e "${RED}[ERROR] $1${NC}" >&2; }

# ─── Required ports ───────────────────────────────────────────────────────────
REQUIRED_PORTS=(8080 8081 8082 8083 8084 8085 9000 9090 3000 9092 5432 5433 5434 5435 2181)

# ─── Defaults ─────────────────────────────────────────────────────────────────
BUILD=false
DETACH=false
FOLLOW_LOGS=false
DOWN=false
INSTALL_DOCKER=false
WAIT_TIMEOUT=120   # seconds to wait for services to become healthy

usage() {
    write_header
    echo -e "${BOLD}Usage:${NC} ./start.sh [options]"
    echo ""
    echo -e "${BOLD}Options:${NC}"
    echo "  --build           Force rebuild of all Docker images"
    echo "  --detach          Run containers in the background"
    echo "  --logs            Follow container logs after startup (use with --detach)"
    echo "  --down            Stop and remove all containers/networks/volumes"
    echo "  --install-docker  Auto-install Docker Engine & Compose via apt (requires sudo)"
    echo "  --timeout <sec>   Seconds to wait for services to be healthy (default: 120)"
    echo "  --help            Show this help message"
    echo ""
    echo -e "${BOLD}Examples:${NC}"
    echo "  ./start.sh --install-docker        # Install Docker then start"
    echo "  ./start.sh --build --detach        # Rebuild and start in background"
    echo "  ./start.sh --detach --logs         # Start and follow logs"
    echo "  ./start.sh --down                  # Stop and remove everything"
    exit 0
}

# ─── Parse arguments ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
    case $1 in
        --build)          BUILD=true ;;
        --detach)         DETACH=true ;;
        --logs)           FOLLOW_LOGS=true ;;
        --down)           DOWN=true ;;
        --install-docker) INSTALL_DOCKER=true ;;
        --timeout)        shift; WAIT_TIMEOUT="${1:?--timeout requires a value}"; ;;
        --help)           usage ;;
        *) write_fail "Unknown option: $1. Use --help for usage."; exit 1 ;;
    esac
    shift
done

write_header

# ─── Must run as non-root with sudo available, OR as root ─────────────────────
if [[ $EUID -ne 0 ]] && ! sudo -n true 2>/dev/null; then
    write_warn "This script may need sudo for some operations (Docker install, UFW)."
    write_warn "Run as root or ensure your user has passwordless sudo, or run with sudo."
fi

# ─── Verify Ubuntu ────────────────────────────────────────────────────────────
write_step "Verifying Ubuntu environment..."
if ! grep -qi "ubuntu" /etc/os-release 2>/dev/null; then
    write_warn "This script is designed for Ubuntu. Proceeding anyway..."
else
    UBUNTU_VERSION=$(grep VERSION_ID /etc/os-release | cut -d '"' -f2)
    write_success "Ubuntu $UBUNTU_VERSION detected"
fi

# ─── Install Docker (optional) ────────────────────────────────────────────────
install_docker() {
    write_step "Installing Docker Engine via apt..."
    sudo apt-get update -qq
    sudo apt-get install -y -qq ca-certificates curl gnupg lsb-release

    sudo install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
        | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    sudo chmod a+r /etc/apt/keyrings/docker.gpg

    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" \
        | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

    sudo apt-get update -qq
    sudo apt-get install -y -qq docker-ce docker-ce-cli containerd.io \
        docker-buildx-plugin docker-compose-plugin

    # Allow current user to run Docker without sudo
    if [[ $EUID -ne 0 ]]; then
        sudo usermod -aG docker "$USER"
        write_warn "User '$USER' added to the 'docker' group."
        write_warn "You may need to log out and back in for group changes to take effect."
        write_warn "For this session, commands will be run with sudo."
        DOCKER_PREFIX="sudo"
    fi

    sudo systemctl enable --now docker
    write_success "Docker installed and started"
}

if [ "$INSTALL_DOCKER" = true ]; then
    install_docker
fi

DOCKER_PREFIX=""

# ─── Check Docker ─────────────────────────────────────────────────────────────
write_step "Checking Docker Engine..."
if ! ${DOCKER_PREFIX} docker info > /dev/null 2>&1; then
    if command -v docker > /dev/null 2>&1; then
        write_step "Docker installed but not running. Starting Docker service..."
        sudo systemctl start docker
        sleep 3
        if ! sudo docker info > /dev/null 2>&1; then
            write_fail "Docker failed to start. Check: sudo systemctl status docker"
            exit 1
        fi
        DOCKER_PREFIX="sudo"
    else
        write_fail "Docker not found. Re-run with --install-docker to install it automatically."
        exit 1
    fi
fi
DOCKER_VERSION=$(${DOCKER_PREFIX} docker version --format '{{.Server.Version}}' 2>/dev/null)
write_success "Docker Engine $DOCKER_VERSION is running"

# ─── Check Docker Compose ─────────────────────────────────────────────────────
write_step "Checking Docker Compose..."
COMPOSE_CMD=""
if ${DOCKER_PREFIX} docker compose version > /dev/null 2>&1; then
    COMPOSE_CMD="${DOCKER_PREFIX} docker compose"
elif command -v docker-compose > /dev/null 2>&1; then
    COMPOSE_CMD="${DOCKER_PREFIX} docker-compose"
else
    write_fail "Docker Compose plugin not found. Re-run with --install-docker to install it."
    exit 1
fi
COMPOSE_VERSION=$(${DOCKER_PREFIX} docker compose version --short 2>/dev/null || docker-compose version --short 2>/dev/null)
write_success "Docker Compose $COMPOSE_VERSION found"

# ─── Handle --down ────────────────────────────────────────────────────────────
if [ "$DOWN" = true ]; then
    write_step "Stopping and removing all containers, networks and volumes..."
    $COMPOSE_CMD down --remove-orphans --volumes
    write_success "All containers stopped and removed."
    exit 0
fi

# ─── System resource check ────────────────────────────────────────────────────
write_step "Checking system resources..."

AVAIL_MEM_MB=$(awk '/MemAvailable/ { printf "%d", $2/1024 }' /proc/meminfo)
if (( AVAIL_MEM_MB < 2048 )); then
    write_warn "Available RAM: ${AVAIL_MEM_MB}MB. Recommended minimum is 2048MB for all services."
else
    write_success "Available RAM: ${AVAIL_MEM_MB}MB"
fi

AVAIL_DISK_GB=$(df -BG . | awk 'NR==2 { gsub("G",""); print $4 }')
if (( AVAIL_DISK_GB < 5 )); then
    write_warn "Available disk: ${AVAIL_DISK_GB}GB. Recommended minimum is 5GB."
else
    write_success "Available disk: ${AVAIL_DISK_GB}GB"
fi

# ─── Check for port conflicts ─────────────────────────────────────────────────
write_step "Checking for port conflicts..."
BLOCKED_PORTS=()
for port in "${REQUIRED_PORTS[@]}"; do
    if ss -tlnp 2>/dev/null | grep -q ":${port} " || \
       netstat -tlnp 2>/dev/null | grep -q ":${port} "; then
        # Ignore if the port is already used by one of our own containers
        if ! ${DOCKER_PREFIX} docker ps --format '{{.Ports}}' 2>/dev/null | grep -q ":${port}->"; then
            BLOCKED_PORTS+=("$port")
        fi
    fi
done
if [ ${#BLOCKED_PORTS[@]} -gt 0 ]; then
    write_warn "The following ports are already in use: ${BLOCKED_PORTS[*]}"
    write_warn "This may cause service startup failures."
else
    write_success "All required ports are available"
fi

# ─── UFW firewall — open application ports ────────────────────────────────────
if command -v ufw > /dev/null 2>&1 && sudo ufw status 2>/dev/null | grep -q "Status: active"; then
    write_step "UFW is active. Opening application ports..."
    APP_PORTS=(8080 8081 8082 8083 8084 8085 9000 9090 3000)
    for port in "${APP_PORTS[@]}"; do
        sudo ufw allow "$port"/tcp > /dev/null 2>&1 && true
    done
    write_success "UFW rules added for ports: ${APP_PORTS[*]}"
fi

# ─── Check required environment variables ─────────────────────────────────────
write_step "Checking environment variables..."
MISSING=()
[ -z "${MAIL_USERNAME:-}" ] && MISSING+=("MAIL_USERNAME")
[ -z "${MAIL_PASSWORD:-}" ] && MISSING+=("MAIL_PASSWORD")

if [ ${#MISSING[@]} -gt 0 ]; then
    echo ""
    write_warn "The following environment variables are not set:"
    for v in "${MISSING[@]}"; do echo -e "${YELLOW}    - $v${NC}"; done
    echo -e "${YELLOW}  The notification-service will not send emails without them.${NC}"
    echo -e "${YELLOW}  Export them before running, e.g.:${NC}"
    echo -e "${YELLOW}    export MAIL_USERNAME=\"your@gmail.com\"${NC}"
    echo -e "${YELLOW}    export MAIL_PASSWORD=\"your-app-password\"${NC}"
    echo -e "${YELLOW}  Or create a .env file in this directory.${NC}"
    echo ""
else
    write_success "Environment variables OK"
fi

# ─── Build & Start services ───────────────────────────────────────────────────
UP_ARGS=""
[ "$BUILD" = true ]  && UP_ARGS="$UP_ARGS --build"
[ "$DETACH" = true ] && UP_ARGS="$UP_ARGS --detach"

write_step "Starting all services..."
echo ""

$COMPOSE_CMD up $UP_ARGS

# ─── Wait for healthy services (detached mode only) ───────────────────────────
wait_for_services() {
    write_step "Waiting for all services to become healthy (timeout: ${WAIT_TIMEOUT}s)..."
    local elapsed=0
    local interval=5
    local services=(api-gateway order-service inventory-service payment-service billing-service notification-service)

    while (( elapsed < WAIT_TIMEOUT )); do
        local all_healthy=true
        for svc in "${services[@]}"; do
            local state
            state=$(${DOCKER_PREFIX} docker inspect --format='{{.State.Health.Status}}' "$svc" 2>/dev/null || echo "none")
            if [[ "$state" != "healthy" && "$state" != "none" ]]; then
                all_healthy=false
                break
            fi
            # Fall back to running check if no healthcheck defined
            local running
            running=$(${DOCKER_PREFIX} docker inspect --format='{{.State.Running}}' "$svc" 2>/dev/null || echo "false")
            if [[ "$running" != "true" ]]; then
                all_healthy=false
                break
            fi
        done
        if [ "$all_healthy" = true ]; then
            write_success "All services are running"
            return 0
        fi
        sleep $interval
        elapsed=$(( elapsed + interval ))
        echo -ne "\r  Waited ${elapsed}s / ${WAIT_TIMEOUT}s..."
    done
    echo ""
    write_warn "Timeout reached. Some services may still be starting up."
    write_warn "Check status with: $COMPOSE_CMD ps"
}

# ─── Post-startup info (only in detached mode) ────────────────────────────────
if [ "$DETACH" = true ]; then
    wait_for_services
    echo ""
    write_success "Platform is up!"
    echo ""
    SERVER_IP=$(hostname -I | awk '{print $1}')
    echo -e "${CYAN}${BOLD}  Service Endpoints:${NC}"
    echo "    API Gateway        -> http://${SERVER_IP}:8080   (all client traffic goes here)"
    echo ""
    echo "    Order Service      -> http://${SERVER_IP}:8081   (internal)"
    echo "    Inventory Service  -> http://${SERVER_IP}:8082   (internal)"
    echo "    Payment Service    -> http://${SERVER_IP}:8083   (internal)"
    echo "    Billing Service    -> http://${SERVER_IP}:8084   (internal)"
    echo "    Notification Svc   -> http://${SERVER_IP}:8085   (internal)"
    echo ""
    echo "    Kafka UI           -> http://${SERVER_IP}:9000"
    echo "    Prometheus         -> http://${SERVER_IP}:9090"
    echo "    Grafana            -> http://${SERVER_IP}:3000   (admin / admin)"
    echo ""
    echo -e "${CYAN}${BOLD}  Useful commands:${NC}"
    echo "    $COMPOSE_CMD ps                  # Check container status"
    echo "    $COMPOSE_CMD logs -f             # Follow all logs"
    echo "    $COMPOSE_CMD logs -f <service>   # Follow a specific service"
    echo "    $COMPOSE_CMD restart <service>   # Restart a specific service"
    echo "    ./start.sh --down                # Stop and remove everything"
    echo ""

    if [ "$FOLLOW_LOGS" = true ]; then
        write_step "Following logs (Ctrl+C to stop)..."
        $COMPOSE_CMD logs -f
    fi
fi
