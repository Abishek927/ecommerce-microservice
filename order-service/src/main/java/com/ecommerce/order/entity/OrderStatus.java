package com.ecommerce.order.entity;

public enum OrderStatus {
    PENDING,
    INVENTORY_RESERVED,
    INVENTORY_FAILED,
    PAYMENT_PROCESSING,
    COMPLETED,
    PAYMENT_FAILED,
    CANCELLED
}
