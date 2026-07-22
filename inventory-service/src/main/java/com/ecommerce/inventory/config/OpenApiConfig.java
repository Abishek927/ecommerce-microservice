package com.ecommerce.inventory.config;

import io.swagger.v3.oas.annotations.OpenAPIDefinition;
import io.swagger.v3.oas.annotations.info.Contact;
import io.swagger.v3.oas.annotations.enums.SecuritySchemeType;
import io.swagger.v3.oas.annotations.info.Info;
import io.swagger.v3.oas.annotations.security.SecurityRequirement;
import io.swagger.v3.oas.annotations.security.SecurityScheme;
import io.swagger.v3.oas.annotations.servers.Server;
import io.swagger.v3.oas.annotations.tags.Tag;
import org.springframework.context.annotation.Configuration;

@Configuration
@OpenAPIDefinition(
        info = @Info(
                title = "Inventory Service API",
                version = "1.0.0",
                description = "Manages product stock levels for the Ecommerce platform.",
                contact = @Contact(name = "Ecommerce Platform Team", email = "dev@ecommerce.com")
        ),
        servers = {
                @Server(url = "http://localhost:8080", description = "Via API Gateway"),
                @Server(url = "http://localhost:8082", description = "Direct")
        },
        tags = {
                @Tag(name = "Inventory", description = "Add and check product stock")
        },
        security = @SecurityRequirement(name = "bearerAuth")
)
@SecurityScheme(
        name = "bearerAuth",
        type = SecuritySchemeType.HTTP,
        scheme = "bearer",
        bearerFormat = "JWT",
        description = "Paste the JWT only (Swagger adds the 'Bearer ' prefix automatically)."
)
public class OpenApiConfig {
}
