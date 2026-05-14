package com.ecommerce.inventory.controller;

import com.ecommerce.inventory.dto.StockRequest;
import com.ecommerce.inventory.entity.Inventory;
import com.ecommerce.inventory.service.InventoryService;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

import java.util.List;

@RestController
@RequestMapping("/api/inventory")
@RequiredArgsConstructor
public class InventoryController {

    private final InventoryService inventoryService;

    @PostMapping("/stock")
    public ResponseEntity<Inventory> addStock(@Valid @RequestBody StockRequest request) {
        Inventory inventory = inventoryService.addStock(
                request.getProductId(), request.getProductName(), request.getQuantity());
        return ResponseEntity.ok(inventory);
    }
}
