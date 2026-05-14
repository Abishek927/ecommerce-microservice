package com.ecommerce.payment.service;

import com.ecommerce.payment.entity.Payment;
import com.ecommerce.payment.entity.PaymentStatus;
import com.ecommerce.payment.event.InventoryReservedEvent;
import com.ecommerce.payment.event.PaymentFailedEvent;
import com.ecommerce.payment.event.PaymentSuccessEvent;
import com.ecommerce.payment.repository.PaymentRepository;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDateTime;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class PaymentService {

    private final PaymentRepository paymentRepository;
    private final KafkaTemplate<String, Object> kafkaTemplate;

    @Value("${kafka.topics.payment-success}")
    private String paymentSuccessTopic;

    @Value("${kafka.topics.payment-failed}")
    private String paymentFailedTopic;

    @Transactional
    public void processPayment(InventoryReservedEvent event) {
        log.info("Processing payment for orderId: {} amount: {}", event.getOrderId(), event.getTotalAmount());

        Payment payment = Payment.builder()
                .orderId(event.getOrderId())
                .userId(event.getUserId())
                .userEmail(event.getUserEmail())
                .amount(event.getTotalAmount())
                .status(PaymentStatus.PROCESSING)
                .build();

        payment = paymentRepository.save(payment);

        // Simulate payment gateway call (90% success rate for demo)
        boolean paymentSuccessful = simulatePaymentGateway();

        if (paymentSuccessful) {
            String transactionId = UUID.randomUUID().toString();
            payment.setStatus(PaymentStatus.SUCCESS);
            payment.setTransactionId(transactionId);
            paymentRepository.save(payment);

            PaymentSuccessEvent successEvent = PaymentSuccessEvent.builder()
                    .orderId(event.getOrderId())
                    .userId(event.getUserId())
                    .userEmail(event.getUserEmail())
                    .amount(event.getTotalAmount())
                    .transactionId(transactionId)
                    .timestamp(LocalDateTime.now())
                    .build();

            kafkaTemplate.send(paymentSuccessTopic, event.getOrderId(), successEvent);
            log.info("Payment SUCCESS for orderId: {} txId: {}", event.getOrderId(), transactionId);
        } else {
            payment.setStatus(PaymentStatus.FAILED);
            payment.setFailureReason("Payment declined by gateway");
            paymentRepository.save(payment);

            PaymentFailedEvent failedEvent = PaymentFailedEvent.builder()
                    .orderId(event.getOrderId())
                    .userId(event.getUserId())
                    .reason("Payment declined by gateway")
                    .timestamp(LocalDateTime.now())
                    .build();

            kafkaTemplate.send(paymentFailedTopic, event.getOrderId(), failedEvent);
            log.warn("Payment FAILED for orderId: {}", event.getOrderId());
        }
    }

    private boolean simulatePaymentGateway() {
        // Simulates a payment gateway: 90% success rate
        return Math.random() < 0.9;
    }
}
