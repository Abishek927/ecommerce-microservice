package com.ecommerce.inventory.service;

import com.ecommerce.inventory.entity.Inventory;
import com.ecommerce.inventory.event.*;
import com.ecommerce.inventory.repository.InventoryRepository;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDateTime;
import java.util.Optional;

@Service
@RequiredArgsConstructor
@Slf4j
public class InventoryService {

    private final InventoryRepository inventoryRepository;
    private final KafkaTemplate<String, Object> kafkaTemplate;

    @Value("${kafka.topics.inventory-reserved}")
    private String inventoryReservedTopic;

    @Value("${kafka.topics.inventory-failed}")
    private String inventoryFailedTopic;

    @Transactional
    public void processOrderCreatedEvent(OrderCreatedEvent event) {
        log.info("Processing inventory reservation for orderId: {}", event.getOrderId());

        // Check availability for all items first
        for (OrderItemEvent item : event.getItems()) {
            Optional<Inventory> inventoryOpt = inventoryRepository.findByProductId(item.getProductId());
            if (inventoryOpt.isEmpty()) {
                publishInventoryFailed(event.getOrderId(), "Product not found: " + item.getProductId());
                return;
            }
            Inventory inventory = inventoryOpt.get();
            int available = inventory.getAvailableQuantity() - inventory.getReservedQuantity();
            if (available < item.getQuantity()) {
                publishInventoryFailed(event.getOrderId(),
                        "Insufficient stock for product: " + item.getProductName()
                                + " (available: " + available + ", requested: " + item.getQuantity() + ")");
                return;
            }
        }

        // Reserve stock for all items
        for (OrderItemEvent item : event.getItems()) {
            Inventory inventory = inventoryRepository.findByProductId(item.getProductId()).get();
            inventory.setReservedQuantity(inventory.getReservedQuantity() + item.getQuantity());
            inventoryRepository.save(inventory);
        }

        InventoryReservedEvent reservedEvent = InventoryReservedEvent.builder()
                .orderId(event.getOrderId())
                .userId(event.getUserId())
                .userEmail(event.getUserEmail())
                .items(event.getItems())
                .totalAmount(event.getTotalAmount())
                .timestamp(LocalDateTime.now())
                .build();

        kafkaTemplate.send(inventoryReservedTopic, event.getOrderId(), reservedEvent);
        log.info("Published InventoryReservedEvent for orderId: {}", event.getOrderId());
    }

    private void publishInventoryFailed(String orderId, String reason) {
        log.warn("Inventory reservation failed for orderId: {} reason: {}", orderId, reason);
        InventoryFailedEvent event = InventoryFailedEvent.builder()
                .orderId(orderId)
                .reason(reason)
                .timestamp(LocalDateTime.now())
                .build();
        kafkaTemplate.send(inventoryFailedTopic, orderId, event);
    }

    public Inventory addStock(String productId, String productName, int quantity) {
        Inventory inventory = inventoryRepository.findByProductId(productId)
                .orElse(Inventory.builder()
                        .productId(productId)
                        .productName(productName)
                        .availableQuantity(0)
                        .reservedQuantity(0)
                        .build());
        inventory.setAvailableQuantity(inventory.getAvailableQuantity() + quantity);
        return inventoryRepository.save(inventory);
    }
}
