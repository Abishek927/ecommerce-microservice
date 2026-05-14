package com.ecommerce.gateway.filter;

import lombok.extern.slf4j.Slf4j;
import org.slf4j.MDC;
import org.springframework.cloud.gateway.filter.GatewayFilterChain;
import org.springframework.cloud.gateway.filter.GlobalFilter;
import org.springframework.core.Ordered;
import org.springframework.http.server.reactive.ServerHttpRequest;
import org.springframework.stereotype.Component;
import org.springframework.web.server.ServerWebExchange;
import reactor.core.publisher.Mono;

import java.util.UUID;

/**
 * Global filter that logs every inbound request and outbound response.
 * <p>
 * A short {@code requestId} is generated per request and attached to the MDC
 * so that all log lines for a single request share the same ID.
 * Runs at order {@code -2} — before the authentication filter.
 */
@Slf4j
@Component
public class LoggingFilter implements GlobalFilter, Ordered {

    private static final String REQUEST_ID_HEADER = "X-Request-Id";

    @Override
    public Mono<Void> filter(ServerWebExchange exchange, GatewayFilterChain chain) {
        ServerHttpRequest request = exchange.getRequest();

        String requestId = UUID.randomUUID().toString().replace("-", "").substring(0, 12);
        long   startTime = System.currentTimeMillis();

        String clientIp = request.getRemoteAddress() != null
                ? request.getRemoteAddress().getAddress().getHostAddress()
                : "unknown";

        MDC.put("requestId", requestId);

        log.info("→ REQUEST  [{}] {} {} | client={} | headers={}",
                requestId,
                request.getMethod(),
                request.getPath().value(),
                clientIp,
                request.getHeaders().toSingleValueMap()
        );

        // Forward the request-id to downstream services
        ServerHttpRequest mutatedRequest = request.mutate()
                .header(REQUEST_ID_HEADER, requestId)
                .build();

        return chain.filter(exchange.mutate().request(mutatedRequest).build())
                .then(Mono.fromRunnable(() -> {
                    long duration = System.currentTimeMillis() - startTime;
                    log.info("← RESPONSE [{}] {} {} | status={} | duration={}ms",
                            requestId,
                            request.getMethod(),
                            request.getPath().value(),
                            exchange.getResponse().getStatusCode(),
                            duration
                    );
                    MDC.remove("requestId");
                }));
    }

    @Override
    public int getOrder() {
        return -2;
    }
}
