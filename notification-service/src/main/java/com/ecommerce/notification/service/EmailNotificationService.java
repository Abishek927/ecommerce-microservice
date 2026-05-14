package com.ecommerce.notification.service;

import com.ecommerce.notification.event.PaymentSuccessEvent;
import jakarta.mail.MessagingException;
import jakarta.mail.internet.MimeMessage;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.mail.javamail.JavaMailSender;
import org.springframework.mail.javamail.MimeMessageHelper;
import org.springframework.stereotype.Service;
import org.thymeleaf.TemplateEngine;
import org.thymeleaf.context.Context;

import java.time.format.DateTimeFormatter;

@Service
@RequiredArgsConstructor
@Slf4j
public class EmailNotificationService {

    private final JavaMailSender mailSender;
    private final TemplateEngine templateEngine;

    @Value("${mail.from}")
    private String fromEmail;

    public void sendPaymentConfirmationEmail(PaymentSuccessEvent event) {
        try {
            Context context = new Context();
            context.setVariable("orderId", event.getOrderId());
            context.setVariable("transactionId", event.getTransactionId());
            context.setVariable("amount", event.getAmount());
            context.setVariable("userEmail", event.getUserEmail());
            context.setVariable("timestamp",
                    event.getTimestamp() != null
                            ? event.getTimestamp().format(DateTimeFormatter.ofPattern("dd MMM yyyy HH:mm:ss"))
                            : "N/A");

            String htmlContent = templateEngine.process("payment-confirmation", context);

            MimeMessage message = mailSender.createMimeMessage();
            MimeMessageHelper helper = new MimeMessageHelper(message, true, "UTF-8");
            helper.setFrom(fromEmail);
            helper.setTo(event.getUserEmail());
            helper.setSubject("Payment Confirmed - Order #" + event.getOrderId());
            helper.setText(htmlContent, true);

            mailSender.send(message);
            log.info("Payment confirmation email sent to: {} for orderId: {}",
                    event.getUserEmail(), event.getOrderId());

        } catch (MessagingException e) {
            log.error("Failed to send email to: {} for orderId: {}",
                    event.getUserEmail(), event.getOrderId(), e);
        }
    }
}
