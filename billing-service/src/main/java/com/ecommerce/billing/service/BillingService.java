package com.ecommerce.billing.service;

import com.ecommerce.billing.entity.Invoice;
import com.ecommerce.billing.event.PaymentSuccessEvent;
import com.ecommerce.billing.repository.InvoiceRepository;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDateTime;
import java.time.format.DateTimeFormatter;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class BillingService {

    private final InvoiceRepository invoiceRepository;

    @Transactional
    public void generateInvoice(PaymentSuccessEvent event) {
        if (invoiceRepository.findByOrderId(event.getOrderId()).isPresent()) {
            log.warn("Invoice already exists for orderId: {}", event.getOrderId());
            return;
        }

        String invoiceNumber = "INV-" + LocalDateTime.now().format(DateTimeFormatter.ofPattern("yyyyMMdd"))
                + "-" + UUID.randomUUID().toString().substring(0, 8).toUpperCase();

        Invoice invoice = Invoice.builder()
                .invoiceNumber(invoiceNumber)
                .orderId(event.getOrderId())
                .userId(event.getUserId())
                .userEmail(event.getUserEmail())
                .amount(event.getAmount())
                .transactionId(event.getTransactionId())
                .build();

        invoice = invoiceRepository.save(invoice);
        log.info("Invoice {} generated for orderId: {} amount: {}",
                invoice.getInvoiceNumber(), event.getOrderId(), event.getAmount());
    }
}
