package com.ecommerce.billing.controller;

import com.ecommerce.billing.entity.Invoice;
import com.ecommerce.billing.repository.InvoiceRepository;
import lombok.RequiredArgsConstructor;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.List;

@RestController
@RequestMapping("/api/billing")
@RequiredArgsConstructor
public class BillingController {

    private final InvoiceRepository invoiceRepository;

    @GetMapping("/invoices/order/{orderId}")
    public ResponseEntity<Invoice> getInvoiceByOrder(@PathVariable String orderId) {
        return invoiceRepository.findByOrderId(orderId)
                .map(ResponseEntity::ok)
                .orElse(ResponseEntity.notFound().build());
    }

    @GetMapping("/invoices/user/{userId}")
    public ResponseEntity<List<Invoice>> getInvoicesByUser(@PathVariable String userId) {
        return ResponseEntity.ok(invoiceRepository.findByUserId(userId));
    }
}
