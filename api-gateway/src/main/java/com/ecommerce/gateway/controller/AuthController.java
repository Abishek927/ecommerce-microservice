package com.ecommerce.gateway.controller;

import com.ecommerce.gateway.util.JwtUtil;
import io.swagger.v3.oas.annotations.Operation;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;
import reactor.core.publisher.Mono;

import static org.springframework.http.HttpStatus.BAD_REQUEST;

@RestController
@RequestMapping("/api/auth")
@RequiredArgsConstructor
public class AuthController {

    private final JwtUtil jwtUtil;

    @PostMapping("/login")
    @Operation(summary = "Generate a JWT token", description = "Public login endpoint used to mint a JWT for Swagger and gateway requests.", security = {})
    public Mono<LoginResponse> login(@RequestBody Mono<LoginRequest> requestMono) {
        return requestMono
                .map(this::normalize)
                .map(this::authenticate)
                .map(loginRequest -> new LoginResponse(
                        jwtUtil.generateToken(loginRequest.username(), loginRequest.role()),
                        "Bearer",
                        jwtUtil.getExpirationSeconds(),
                        loginRequest.username(),
                        loginRequest.role()
                ))
                .switchIfEmpty(Mono.error(new ResponseStatusException(BAD_REQUEST, "Request body is required")));
    }

    private LoginRequest normalize(LoginRequest request) {
        if (request == null) {
            throw new ResponseStatusException(BAD_REQUEST, "Request body is required");
        }

        return new LoginRequest(
                request.username() == null ? null : request.username().trim(),
                request.password() == null ? null : request.password().trim(),
                request.role() == null || request.role().isBlank() ? "USER" : request.role().trim().toUpperCase()
        );
    }

    private LoginRequest authenticate(LoginRequest request) {
        if (request.username() == null || request.username().isBlank()) {
            throw new ResponseStatusException(BAD_REQUEST, "username is required");
        }
        if (request.password() == null || request.password().isBlank()) {
            throw new ResponseStatusException(BAD_REQUEST, "password is required");
        }
        return request;
    }

    record LoginRequest(String username, String password, String role) {
    }

    record LoginResponse(String token, String tokenType, long expiresInSeconds, String userId, String role) {
    }
}