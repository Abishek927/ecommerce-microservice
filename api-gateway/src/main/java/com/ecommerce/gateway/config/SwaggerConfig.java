package com.ecommerce.gateway.config;

import io.swagger.v3.oas.models.Components;
import io.swagger.v3.oas.models.OpenAPI;
import io.swagger.v3.oas.models.info.Contact;
import io.swagger.v3.oas.models.info.Info;
import io.swagger.v3.oas.models.info.License;
import io.swagger.v3.oas.models.security.SecurityRequirement;
import io.swagger.v3.oas.models.security.SecurityScheme;
import io.swagger.v3.oas.models.servers.Server;
import org.springdoc.core.models.GroupedOpenApi;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.cloud.gateway.route.RouteDefinition;
import org.springframework.cloud.gateway.route.RouteDefinitionLocator;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Lazy;

import java.util.ArrayList;
import java.util.List;

@Configuration
public class SwaggerConfig {

    /**
     * Global OpenAPI metadata shown on the Swagger UI landing page.
     */
    @Bean
    public OpenAPI ecommerceOpenAPI(@Value("${server.port:8080}") int port) {
        return new OpenAPI()
                .info(new Info()
                        .title("Ecommerce Microservices API")
                        .description("""
                                Aggregated API documentation for the Ecommerce platform.
                                
                                Use the **Select a definition** dropdown (top-right) to switch between services:
                                - **order-service** — Place and track orders
                                - **inventory-service** — Manage product stock
                                - **payment-service** — Query payment records
                                - **billing-service** — Retrieve invoices
                                - **notification-service** — Notification health & info
                                """)
                        .version("1.0.0")
                        .contact(new Contact()
                                .name("Ecommerce Platform Team")
                                .email("dev@ecommerce.com"))
                        .license(new License()
                                .name("Apache 2.0")
                                .url("https://www.apache.org/licenses/LICENSE-2.0")))
                .servers(List.of(
                        new Server().url("http://localhost:" + port).description("Local / Docker")
                ))
                .addSecurityItem(new SecurityRequirement().addList("bearerAuth"))
                .components(new Components().addSecuritySchemes("bearerAuth",
                        new SecurityScheme()
                                .name("bearerAuth")
                                .type(SecurityScheme.Type.HTTP)
                                .scheme("bearer")
                                .bearerFormat("JWT")
                                .description("Paste the JWT only (Swagger adds the 'Bearer ' prefix automatically).")));
    }

    /**
     * Dynamically creates one {@link GroupedOpenApi} per gateway route so that
     * Swagger UI shows a separate spec for every downstream microservice.
     *
     * Each service must expose {@code /v3/api-docs} (springdoc default).
     * The gateway re-exposes them at {@code /<service-id>/v3/api-docs} via the
     * api-docs routes defined in application.yml.
     */
    @Bean
    @Lazy(false)
    public List<GroupedOpenApi> serviceApis(RouteDefinitionLocator locator) {
        List<GroupedOpenApi> groups = new ArrayList<>();
        List<RouteDefinition> definitions = locator.getRouteDefinitions().collectList().block();
        if (definitions == null) return groups;

        definitions.stream()
                .map(RouteDefinition::getId)
                // only include our microservice routes, not the api-docs proxy routes
                .filter(id -> !id.endsWith("-docs"))
                .forEach(serviceId -> groups.add(
                        GroupedOpenApi.builder()
                                .group(serviceId)
                                .pathsToMatch("/" + serviceId.replace("-", "/") + "/**",
                                              getServiceBasePath(serviceId) + "/**")
                                .build()
                ));
        return groups;
    }

    private String getServiceBasePath(String serviceId) {
        return switch (serviceId) {
            case "order-service"        -> "/api/orders";
            case "inventory-service"    -> "/api/inventory";
            case "payment-service"      -> "/api/payments";
            case "billing-service"      -> "/api/billing";
            case "notification-service" -> "/api/notifications";
            default                     -> "/api/" + serviceId;
        };
    }
}
