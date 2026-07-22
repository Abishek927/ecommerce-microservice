# Kubernetes Deployment

Kubernetes manifests for the ecommerce microservices platform. These mirror the
`docker-compose.yml` topology: 6 Spring Boot services, Kafka + Zookeeper, four
PostgreSQL databases, and the Prometheus/Grafana monitoring stack.

## Layout

```
k8s/
├── namespace.yaml              # ecommerce namespace
├── kustomization.yaml          # apply everything with `kubectl apply -k k8s/`
├── deploy.sh                   # helper script (local or ECR images)
├── ingress.yaml                # optional ingress -> api-gateway
├── config/
│   ├── configmap.yaml          # non-secret shared config
│   └── secrets.yaml            # dev secrets (replace in production!)
├── infrastructure/
│   ├── zookeeper.yaml          # StatefulSet + headless Service
│   ├── kafka.yaml              # StatefulSet + headless Service
│   └── postgres.yaml           # 4 StatefulSets (order/inventory/payment/billing)
├── services/
│   ├── api-gateway.yaml        # Deployment + LoadBalancer Service (port 80 -> 8080)
│   ├── order-service.yaml      # 8081
│   ├── inventory-service.yaml  # 8082
│   ├── payment-service.yaml    # 8083
│   ├── billing-service.yaml    # 8084
│   └── notification-service.yaml # 8085
└── monitoring/
    ├── prometheus.yaml         # Deployment + RBAC + pod-annotation scraping
    └── grafana.yaml            # Deployment + provisioned Prometheus datasource
```

## Prerequisites

- A running cluster: minikube, kind, Docker Desktop Kubernetes, or EKS.
- `kubectl` configured to point at that cluster.
- Container images available to the cluster (see below).

## Quick start (local — minikube)

1. Build the service images (from the repo root):

   ```bash
   docker compose build
   # or build individually: docker build -t order-service:latest ./order-service
   ```

2. Make images available to the cluster and deploy:

   ```bash
   cd k8s
   ./deploy.sh --load-minikube
   ```

   > Docker Desktop / kind users can skip `--load-minikube` (kind users load with
   > `kind load docker-image <name>:latest`). The manifests use
   > `imagePullPolicy: IfNotPresent` so local images are used when present.

3. Access the gateway and Grafana:

   ```bash
   kubectl -n ecommerce port-forward svc/api-gateway 8080:80
   kubectl -n ecommerce port-forward svc/grafana 3000:3000
   ```

## Deploy with images from Amazon ECR

After pushing images with `../push-to-ecr.sh`:

```bash
cd k8s
./deploy.sh --registry 123456789012.dkr.ecr.us-east-1.amazonaws.com --tag latest
```

This rewrites the image references to `<registry>/ecommerce/<service>:<tag>`.
On EKS the `api-gateway` and `grafana` `LoadBalancer` Services provision ELBs:

```bash
kubectl -n ecommerce get svc api-gateway -o wide
```

## Manual apply (without the script)

```bash
kubectl apply -k k8s/
kubectl -n ecommerce get pods -w
```

## Configuration

- **Non-secret values** (Kafka bootstrap, JPA mode, mail host) live in
  `config/configmap.yaml`.
- **Secrets** (DB password, JWT secret, mail + Grafana credentials) live in
  `config/secrets.yaml`. These are **development defaults** — for production use
  `kubectl create secret`, Sealed Secrets, or the External Secrets Operator and
  never commit real credentials.
- Generate a JWT key: `openssl rand -base64 32`.

## Scaling

The stateless services can scale horizontally:

```bash
kubectl -n ecommerce scale deployment/order-service --replicas=3
```

> Kafka, Zookeeper and the PostgreSQL StatefulSets are single-replica here for
> simplicity. Use an operator (Strimzi for Kafka, CloudNativePG / RDS for
> Postgres) for production-grade HA.

## Teardown

```bash
kubectl delete -k k8s/
# PersistentVolumeClaims are retained by default; remove them with:
kubectl -n ecommerce delete pvc --all
```

## Notes / health

- Service-to-service discovery uses Kubernetes DNS, matching the gateway routes
  (`http://order-service:8081`, etc.) already configured in
  `api-gateway/.../application.yml`.
- Liveness/readiness probes hit Spring Boot Actuator `/actuator/health`.
- Prometheus auto-discovers pods via the `prometheus.io/scrape` annotations.
```
