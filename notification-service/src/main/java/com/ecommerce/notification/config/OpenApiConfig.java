package com.ecommerce.notification.config;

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
                title = "Notification Service API",
                version = "1.0.0",
                description = "Sends email notifications for order and payment events via Kafka.",
                contact = @Contact(name = "Ecommerce Platform Team", email = "dev@ecommerce.com")
        ),
        servers = {
                @Server(url = "http://localhost:8080", description = "Via API Gateway"),
                @Server(url = "http://localhost:8085", description = "Direct")
        },
        tags = {
                @Tag(name = "Notifications", description = "Notification health and info endpoints")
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
