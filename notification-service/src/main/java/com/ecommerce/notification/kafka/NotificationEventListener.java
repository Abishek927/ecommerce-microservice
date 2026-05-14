package com.ecommerce.notification.kafka;

import com.ecommerce.notification.event.PaymentSuccessEvent;
import com.ecommerce.notification.service.EmailNotificationService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.messaging.handler.annotation.Payload;
import org.springframework.stereotype.Component;

@Component
@RequiredArgsConstructor
@Slf4j
public class NotificationEventListener {

    private final EmailNotificationService emailNotificationService;

    @KafkaListener(
            topics = "${kafka.topics.payment-success}",
            groupId = "notification-service-group",
            properties = {"spring.json.value.default.type=com.ecommerce.notification.event.PaymentSuccessEvent"}
    )
    public void handlePaymentSuccess(@Payload PaymentSuccessEvent event) {
        log.info("Received PaymentSuccessEvent for orderId: {} — sending email to {}",
                event.getOrderId(), event.getUserEmail());
        emailNotificationService.sendPaymentConfirmationEmail(event);
    }
}
