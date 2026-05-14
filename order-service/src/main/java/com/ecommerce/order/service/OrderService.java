package com.ecommerce.order.service;

import com.ecommerce.order.dto.OrderItemRequest;
import com.ecommerce.order.dto.OrderRequest;
import com.ecommerce.order.dto.OrderResponse;
import com.ecommerce.order.entity.Order;
import com.ecommerce.order.entity.OrderItem;
import com.ecommerce.order.entity.OrderStatus;
import com.ecommerce.order.event.OrderCreatedEvent;
import com.ecommerce.order.event.OrderItemEvent;
import com.ecommerce.order.repository.OrderRepository;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.time.LocalDateTime;
import java.util.List;
import java.util.NoSuchElementException;
import java.util.stream.Collectors;

@Service
@RequiredArgsConstructor
@Slf4j
public class OrderService {

    private final OrderRepository orderRepository;
    private final KafkaTemplate<String, Object> kafkaTemplate;

    @Value("${kafka.topics.order-created}")
    private String orderCreatedTopic;

    @Transactional
    public OrderResponse createOrder(OrderRequest request) {
        BigDecimal totalAmount = request.getItems().stream()
                .map(item -> item.getPrice().multiply(BigDecimal.valueOf(item.getQuantity())))
                .reduce(BigDecimal.ZERO, BigDecimal::add);

        List<OrderItem> orderItems = request.getItems().stream()
                .map(this::toOrderItem)
                .collect(Collectors.toList());

        Order order = Order.builder()
                .userId(request.getUserId())
                .userEmail(request.getUserEmail())
                .status(OrderStatus.PENDING)
                .items(orderItems)
                .totalAmount(totalAmount)
                .build();

        order = orderRepository.save(order);
        log.info("Order created with id: {}", order.getId());

        OrderCreatedEvent event = OrderCreatedEvent.builder()
                .orderId(order.getId())
                .userId(order.getUserId())
                .userEmail(order.getUserEmail())
                .items(toOrderItemEvents(request.getItems()))
                .totalAmount(totalAmount)
                .timestamp(LocalDateTime.now())
                .build();

        kafkaTemplate.send(orderCreatedTopic, order.getId(), event);
        log.info("Published OrderCreatedEvent for orderId: {}", order.getId());

        return toResponse(order, "Order placed successfully. Processing...");
    }

    @Transactional
    public void updateOrderStatus(String orderId, OrderStatus status) {
        Order order = orderRepository.findById(orderId)
                .orElseThrow(() -> new NoSuchElementException("Order not found: " + orderId));
        order.setStatus(status);
        orderRepository.save(order);
        log.info("Order {} status updated to {}", orderId, status);
    }

    public OrderResponse getOrder(String orderId) {
        Order order = orderRepository.findById(orderId)
                .orElseThrow(() -> new NoSuchElementException("Order not found: " + orderId));
        return toResponse(order, null);
    }

    public List<OrderResponse> getOrdersByUser(String userId) {
        return orderRepository.findByUserId(userId).stream()
                .map(o -> toResponse(o, null))
                .collect(Collectors.toList());
    }

    // ── Helpers ───────────────────────────────────────────────────────────────

    private OrderItem toOrderItem(OrderItemRequest r) {
        return OrderItem.builder()
                .productId(r.getProductId())
                .productName(r.getProductName())
                .quantity(r.getQuantity())
                .price(r.getPrice())
                .build();
    }

    private List<OrderItemEvent> toOrderItemEvents(List<OrderItemRequest> items) {
        return items.stream()
                .map(i -> OrderItemEvent.builder()
                        .productId(i.getProductId())
                        .productName(i.getProductName())
                        .quantity(i.getQuantity())
                        .price(i.getPrice())
                        .build())
                .collect(Collectors.toList());
    }

    private OrderResponse toResponse(Order order, String message) {
        return OrderResponse.builder()
                .id(order.getId())
                .userId(order.getUserId())
                .userEmail(order.getUserEmail())
                .status(order.getStatus())
                .totalAmount(order.getTotalAmount())
                .createdAt(order.getCreatedAt())
                .message(message)
                .build();
    }
}
