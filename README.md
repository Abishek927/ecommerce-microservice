# E-Commerce Microservices — Event-Driven Architecture with Kafka

A production-ready Spring Boot microservices application built with an event-driven architecture using Apache Kafka. Upon successful payment, an HTML confirmation email is sent to the customer.

---

## Architecture Overview

```
Client
  │
  ▼ POST /api/orders
┌─────────────────┐
│  Order Service  │──── publishes ──▶  [order-created]
│   (port 8081)   │◀─── consumes ───  [inventory-failed]
└─────────────────┘◀─── consumes ───  [payment-success]
                        ◀─── consumes ───  [payment-failed]

[order-created]
  │
  ▼
┌────────────────────┐
│ Inventory Service  │──── publishes ──▶  [inventory-reserved]
│   (port 8082)      │──── publishes ──▶  [inventory-failed]
└────────────────────┘

[inventory-reserved]
  │
  ▼
┌──────────────────┐
│ Payment Service  │──── publishes ──▶  [payment-success]
│   (port 8083)    │──── publishes ──▶  [payment-failed]
└──────────────────┘

[payment-success]
  ├──▶ ┌──────────────────┐
  │    │ Billing Service  │  generates invoice
  │    │   (port 8084)    │
  │    └──────────────────┘
  │
  └──▶ ┌──────────────────────┐
       │ Notification Service │  sends HTML email
       │   (port 8085)        │
       └──────────────────────┘
```

## Kafka Topics

| Topic                | Producer           | Consumer(s)                         |
|----------------------|--------------------|-------------------------------------|
| `order-created`      | Order Service      | Inventory Service                   |
| `inventory-reserved` | Inventory Service  | Payment Service                     |
| `inventory-failed`   | Inventory Service  | Order Service                       |
| `payment-success`    | Payment Service    | Order, Billing, Notification        |
| `payment-failed`     | Payment Service    | Order Service                       |

---

## Services & APIs

### Order Service — `localhost:8081`
| Method | Endpoint                    | Description          |
|--------|-----------------------------|----------------------|
| POST   | `/api/orders`               | Create a new order   |
| GET    | `/api/orders/{orderId}`     | Get order by ID      |
| GET    | `/api/orders/user/{userId}` | Get orders by user   |

### Inventory Service — `localhost:8082`
| Method | Endpoint              | Description       |
|--------|-----------------------|-------------------|
| POST   | `/api/inventory/stock`| Add/update stock  |

### Payment Service — `localhost:8083`
| Method | Endpoint                          | Description             |
|--------|-----------------------------------|-------------------------|
| GET    | `/api/payments/order/{orderId}`   | Get payment by order ID |

### Billing Service — `localhost:8084`
| Method | Endpoint                              | Description              |
|--------|---------------------------------------|--------------------------|
| GET    | `/api/billing/invoices/order/{orderId}` | Get invoice by order   |
| GET    | `/api/billing/invoices/user/{userId}`   | Get invoices by user   |

### Kafka UI — `localhost:9000`
Real-time Kafka topic and consumer group monitoring.

---

## Quick Start

### Prerequisites
- Docker Desktop
- Java 17+ (for local development only)
- Maven 3.9+ (for local development only)

### 1. Configure Email

Copy `.env.example` to `.env` and fill in your SMTP credentials:

```bash
cp .env.example .env
```

Edit `.env`:
```env
MAIL_HOST=smtp.gmail.com
MAIL_PORT=587
MAIL_USERNAME=your-email@gmail.com
MAIL_PASSWORD=your-app-password    # Use a Gmail App Password
MAIL_FROM=noreply@ecommerce.com
```

> **Gmail setup:** Go to Google Account → Security → 2-Step Verification → App passwords → generate one.

### 2. Start All Services

```bash
docker compose --env-file .env up --build
```

### 3. Seed Inventory

Before placing orders, add some product stock:

```bash
curl -X POST http://localhost:8082/api/inventory/stock \
  -H "Content-Type: application/json" \
  -d '{"productId": "PROD-001", "productName": "Wireless Headphones", "quantity": 100}'

curl -X POST http://localhost:8082/api/inventory/stock \
  -H "Content-Type: application/json" \
  -d '{"productId": "PROD-002", "productName": "USB-C Cable", "quantity": 200}'
```

### 4. Place an Order

```bash
curl -X POST http://localhost:8081/api/orders \
  -H "Content-Type: application/json" \
  -d '{
    "userId": "USER-001",
    "userEmail": "customer@example.com",
    "items": [
      {
        "productId": "PROD-001",
        "productName": "Wireless Headphones",
        "quantity": 1,
        "price": 79.99
      },
      {
        "productId": "PROD-002",
        "productName": "USB-C Cable",
        "quantity": 2,
        "price": 9.99
      }
    ]
  }'
```

### 5. Track the Flow

```bash
# Check order status
curl http://localhost:8081/api/orders/{orderId}

# Check payment
curl http://localhost:8083/api/payments/order/{orderId}

# Check invoice
curl http://localhost:8084/api/billing/invoices/order/{orderId}
```

Open **Kafka UI** at http://localhost:9000 to watch messages flowing through topics in real-time.

---

## Project Structure

```
ecommerce-microservices/
├── docker-compose.yml
├── .env.example
├── order-service/
│   ├── Dockerfile
│   ├── pom.xml
│   └── src/main/java/com/ecommerce/order/
│       ├── controller/       # REST endpoints
│       ├── entity/           # JPA entities + enums
│       ├── event/            # Kafka event POJOs
│       ├── kafka/            # Kafka listeners
│       ├── repository/       # Spring Data JPA
│       └── service/          # Business logic
├── inventory-service/
├── payment-service/
├── billing-service/
└── notification-service/     # No DB; sends Thymeleaf HTML emails
```

---

## Technology Stack

| Component        | Technology                     |
|------------------|-------------------------------|
| Framework        | Spring Boot 3.2                |
| Language         | Java 17                        |
| Messaging        | Apache Kafka (Confluent 7.4)   |
| Database         | PostgreSQL 15 (per service)    |
| Email            | Spring Mail + Thymeleaf HTML   |
| Containerization | Docker + Docker Compose        |
| Monitoring       | Kafka UI                       |

---

## Event Flow (Happy Path)

```
1. Client → POST /api/orders
2. Order Service saves order (PENDING) → publishes OrderCreatedEvent
3. Inventory Service reserves stock → publishes InventoryReservedEvent
4. Payment Service processes payment → publishes PaymentSuccessEvent
5. Order Service updates status → COMPLETED
6. Billing Service generates invoice (INV-YYYYMMDD-XXXXXXXX)
7. Notification Service sends HTML email to customer
```

---

## Stopping Services

```bash
docker compose down          # stop containers
docker compose down -v       # stop and remove volumes (wipes all data)
```
