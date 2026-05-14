package com.ecommerce.payment.kafka;

import com.ecommerce.payment.event.InventoryReservedEvent;
import com.ecommerce.payment.service.PaymentService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.stereotype.Component;

@Component
@RequiredArgsConstructor
@Slf4j
public class PaymentEventListener {

    private final PaymentService paymentService;

    @KafkaListener(
            topics = "${kafka.topics.inventory-reserved}",
            groupId = "payment-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.payment.event.InventoryReservedEvent"}
    )
    public void handleInventoryReserved(@Payload InventoryReservedEvent event) {
        log.info("Received InventoryReservedEvent for orderId: {}", event.getOrderId());
        paymentService.processPayment(event);
    }
}
