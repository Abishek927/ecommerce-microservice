package com.ecommerce.order.config;

import org.apache.kafka.clients.admin.NewTopic;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.kafka.config.TopicBuilder;

@Configuration
public class KafkaTopicConfig {

    @Value("${kafka.topics.order-created}")
    private String orderCreatedTopic;

    @Value("${kafka.topics.inventory-reserved}")
    private String inventoryReservedTopic;

    @Value("${kafka.topics.inventory-failed}")
    private String inventoryFailedTopic;

    @Value("${kafka.topics.payment-success}")
    private String paymentSuccessTopic;

    @Value("${kafka.topics.payment-failed}")
    private String paymentFailedTopic;

    @Bean
    public NewTopic orderCreated() {
        return TopicBuilder.name(orderCreatedTopic).partitions(3).replicas(1).build();
    }

    @Bean
    public NewTopic inventoryReserved() {
        return TopicBuilder.name(inventoryReservedTopic).partitions(3).replicas(1).build();
    }

    @Bean
    public NewTopic inventoryFailed() {
        return TopicBuilder.name(inventoryFailedTopic).partitions(3).replicas(1).build();
    }

    @Bean
    public NewTopic paymentSuccess() {
        return TopicBuilder.name(paymentSuccessTopic).partitions(3).replicas(1).build();
    }

    @Bean
    public NewTopic paymentFailed() {
        return TopicBuilder.name(paymentFailedTopic).partitions(3).replicas(1).build();
    }
}
