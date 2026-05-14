package com.ecommerce.inventory.kafka;

import com.ecommerce.inventory.event.OrderCreatedEvent;
import com.ecommerce.inventory.service.InventoryService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.stereotype.Component;

@Component
@RequiredArgsConstructor
@Slf4j
public class InventoryEventListener {

    private final InventoryService inventoryService;

    @KafkaListener(
            topics = "${kafka.topics.order-created}",
            groupId = "inventory-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.inventory.event.OrderCreatedEvent"}
    )
    public void handleOrderCreated(@Payload OrderCreatedEvent event) {
        log.info("Received OrderCreatedEvent for orderId: {}", event.getOrderId());
        inventoryService.processOrderCreatedEvent(event);
    }
}
