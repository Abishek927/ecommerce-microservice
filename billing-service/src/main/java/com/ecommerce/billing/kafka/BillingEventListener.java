package com.ecommerce.billing.kafka;

import com.ecommerce.billing.event.PaymentSuccessEvent;
import com.ecommerce.billing.service.BillingService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.stereotype.Component;

@Component
@RequiredArgsConstructor
@Slf4j
public class BillingEventListener {

    private final BillingService billingService;

    @KafkaListener(
            topics = "${kafka.topics.payment-success}",
            groupId = "billing-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.billing.event.PaymentSuccessEvent"}
    )
    public void handlePaymentSuccess(@Payload PaymentSuccessEvent event) {
        log.info("Received PaymentSuccessEvent for orderId: {}", event.getOrderId());
        billingService.generateInvoice(event);
    }
}
