package com.ecommerce.inventory.controller;

import com.ecommerce.inventory.dto.StockRequest;
import com.ecommerce.inventory.entity.Inventory;
import com.ecommerce.inventory.service.InventoryService;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.responses.ApiResponse;
import io.swagger.v3.oas.annotations.responses.ApiResponses;
import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/inventory")
@RequiredArgsConstructor
@Tag(name = "Inventory", description = "Add and check product stock levels")
public class InventoryController {

    private final InventoryService inventoryService;

    @Operation(summary = "Add stock for a product", description = "Creates or updates inventory for the given product ID.")
    @ApiResponses({
            @ApiResponse(responseCode = "200", description = "Stock updated successfully"),
            @ApiResponse(responseCode = "400", description = "Invalid request payload")
    })
    @PostMapping("/stock")
    public ResponseEntity<Inventory> addStock(@Valid @RequestBody StockRequest request) {
        Inventory inventory = inventoryService.addStock(
                request.getProductId(), request.getProductName(), request.getQuantity());
        return ResponseEntity.ok(inventory);
    }
}
