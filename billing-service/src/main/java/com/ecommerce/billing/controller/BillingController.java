package com.ecommerce.billing.controller;

import com.ecommerce.billing.entity.Invoice;
import com.ecommerce.billing.repository.InvoiceRepository;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.Parameter;
import io.swagger.v3.oas.annotations.responses.ApiResponse;
import io.swagger.v3.oas.annotations.responses.ApiResponses;
import io.swagger.v3.oas.annotations.tags.Tag;
import lombok.RequiredArgsConstructor;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.List;

@RestController
@RequestMapping("/api/billing")
@RequiredArgsConstructor
@Tag(name = "Billing", description = "Retrieve invoices by order or user")
public class BillingController {

    private final InvoiceRepository invoiceRepository;

    @Operation(summary = "Get invoice by order ID", description = "Returns the invoice generated for a specific order.")
    @ApiResponses({
            @ApiResponse(responseCode = "200", description = "Invoice found"),
            @ApiResponse(responseCode = "404", description = "Invoice not found for this order")
    })
    @GetMapping("/invoices/order/{orderId}")
    public ResponseEntity<Invoice> getInvoiceByOrder(
            @Parameter(description = "Order identifier") @PathVariable String orderId) {
        return invoiceRepository.findByOrderId(orderId)
                .map(ResponseEntity::ok)
                .orElse(ResponseEntity.notFound().build());
    }

    @Operation(summary = "Get all invoices for a user")
    @ApiResponse(responseCode = "200", description = "List of invoices")
    @GetMapping("/invoices/user/{userId}")
    public ResponseEntity<List<Invoice>> getInvoicesByUser(
            @Parameter(description = "User identifier") @PathVariable String userId) {
        return ResponseEntity.ok(invoiceRepository.findByUserId(userId));
    }
}
