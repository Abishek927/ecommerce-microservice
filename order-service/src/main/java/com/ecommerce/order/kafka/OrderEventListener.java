package com.ecommerce.order.kafka;

import com.ecommerce.order.entity.OrderStatus;
import com.ecommerce.order.event.InventoryFailedEvent;
import com.ecommerce.order.event.PaymentFailedEvent;
import com.ecommerce.order.event.PaymentSuccessEvent;
import com.ecommerce.order.service.OrderService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.stereotype.Component;

@Component
@RequiredArgsConstructor
@Slf4j
public class OrderEventListener {

    private final OrderService orderService;

    @KafkaListener(
            topics = "${kafka.topics.inventory-failed}",
            groupId = "order-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.order.event.InventoryFailedEvent"}
    )
    public void handleInventoryFailed(@Payload InventoryFailedEvent event) {
        log.warn("Inventory failed for orderId: {} reason: {}", event.getOrderId(), event.getReason());
        orderService.updateOrderStatus(event.getOrderId(), OrderStatus.INVENTORY_FAILED);
    }

    @KafkaListener(
            topics = "${kafka.topics.payment-success}",
            groupId = "order-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.order.event.PaymentSuccessEvent"}
    )
    public void handlePaymentSuccess(@Payload PaymentSuccessEvent event) {
        log.info("Payment successful for orderId: {} txId: {}", event.getOrderId(), event.getTransactionId());
        orderService.updateOrderStatus(event.getOrderId(), OrderStatus.COMPLETED);
    }

    @KafkaListener(
            topics = "${kafka.topics.payment-failed}",
            groupId = "order-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.order.event.PaymentFailedEvent"}
    )
    public void handlePaymentFailed(@Payload PaymentFailedEvent event) {
        log.warn("Payment failed for orderId: {} reason: {}", event.getOrderId(), event.getReason());
        orderService.updateOrderStatus(event.getOrderId(), OrderStatus.PAYMENT_FAILED);
    }
}
