/*
 * Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
 * SPDX-License-Identifier: MIT-0
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy of this
 * software and associated documentation files (the "Software"), to deal in the Software
 * without restriction, including without limitation the rights to use, copy, modify,
 * merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
 * permit persons to whom the Software is furnished to do so.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED,
 * INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
 * PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
 * HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
 * OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
 * SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
 */

package com.amazon.sample.orders.config;

import io.opentelemetry.api.GlobalOpenTelemetry;
import io.opentelemetry.sdk.OpenTelemetrySdk;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.config.BeanPostProcessor;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

/**
 * Registers the SDK of the OpenTelemetry Spring Boot starter as the global OpenTelemetry instance.
 *
 * <p>The starter doesn't register its SDK globally. Libraries that call {@code
 * GlobalOpenTelemetry.get()}, such as {@code opentelemetry-aws-sdk-2.2-autoconfigure}, then get a
 * no-op instance, or, with {@code OTEL_JAVA_GLOBAL_AUTOCONFIGURE_ENABLED=true}, start a second SDK
 * with its own resource and exporter in the same process.
 *
 * <p>Nothing is registered when the starter is disabled ({@code otel.sdk.disabled: true}): its bean
 * is then a no-op instance, not an {@link OpenTelemetrySdk}.
 *
 * <p>{@code GlobalOpenTelemetry.get()} registers a no-op instance for good when it runs first, so
 * the beans that build AWS SDK clients must depend on the {@code OpenTelemetry} bean, as {@link
 * com.amazon.sample.orders.config.messaging.SqsMessagingConfig} does.
 */
@Configuration(proxyBeanMethods = false)
@Slf4j
public class OpenTelemetryGlobalConfiguration {

  @Bean
  static BeanPostProcessor globalOpenTelemetryRegistrar() {
    return new GlobalOpenTelemetryRegistrar();
  }

  static class GlobalOpenTelemetryRegistrar implements BeanPostProcessor {

    @Override
    public Object postProcessAfterInitialization(Object bean, String beanName) {
      if (bean instanceof OpenTelemetrySdk sdk) {
        try {
          GlobalOpenTelemetry.set(sdk);
          log.info("Registered the OpenTelemetry SDK as the global instance");
        } catch (IllegalStateException e) {
          log.warn(
            "Could not register the OpenTelemetry SDK as the global instance, which was already set",
            e
          );
        }
      }
      return bean;
    }
  }
}
