# api-gateway

Единая точка входа в систему (API Gateway) на Spring Cloud Gateway. Принимает запросы клиентов, направляет их к микросервисам, находит адреса сервисов через Eureka и защищает клиентов от недоступных сервисов с помощью circuit breaker.

Описание всей системы и запуск в Docker Compose: [корневой README](../README.md).

## Стек

- Java 17
- Spring Boot 4.0.11 (Actuator)
- Spring Cloud 2025.1.6 (Gateway Server WebFlux, Config Client, Netflix Eureka Client, CircuitBreaker Resilience4j)

## Порт

**8080**.

## Как работает

```text
                  клиент
                    |
                    v
              api-gateway :8080
                    |  маршрут + circuit breaker
        +-----------+------------+
        | lb://user-service      | lb://notification-service
        v                        v
  user-service :8082     notification-service :8081

  адреса экземпляров берутся из discovery-server (Eureka),
  настройки (маршруты, параметры circuit breaker) из config-server
```

### Маршруты

| Путь через шлюз            | Куда направляется                  | Fallback при недоступности   |
|----------------------------|------------------------------------|------------------------------|
| `/api`, `/api/users/**`    | `lb://user-service`                | `/fallback/users`            |
| `/api/notifications/**`    | `lb://notification-service`        | `/fallback/notifications`    |

Запросы передаются сервисам без изменения пути. Адрес `lb://user-service` означает: найти в Eureka экземпляр сервиса `user-service` и распределить нагрузку между экземплярами.

Шлюз передаёт сервисам исходный заголовок `Host` (фильтр `PreserveHostHeader` в `default-filters`). По нему `user-service` строит ссылки HATEOAS, поэтому ссылки в ответах ведут на адрес шлюза (`http://localhost:8080/...`), а не на адрес контейнера сервиса.

Swagger UI сервисов шлюз не проксирует, он доступен напрямую на портах сервисов.

## Запуск

### В составе всей системы (Docker Compose)

Из корня репозитория:

```bash
docker compose up -d --build
```

Шлюз запускается последним, когда `user-service` и `notification-service` уже готовы. Пересобрать и перезапустить только шлюз:

```bash
docker compose up -d --build api-gateway
```

### Из IDE

1. Запусти `discovery-server`, `config-server`, `user-service` и `notification-service`.
2. Запусти `ApiGatewayApplication` из IDE или из папки модуля:

   ```bash
   mvn spring-boot:run
   ```

Проверка: http://localhost:8080/api возвращает ссылки на ресурсы.

## Конфигурация

Настройки шлюза хранятся на `config-server`. В самом проекте остаются только имя приложения и адрес config-server.

`src/main/resources/application.yml`:

```yaml
spring:
  application:
    name: api-gateway
  config:
    import: configserver:${CONFIG_SERVER_URL:http://localhost:8888}
```

Маршруты и параметры circuit breaker лежат в `config-server`, файл `configurations/api-gateway.yml`:

```yaml
server:
  port: 8080

spring:
  cloud:
    gateway:
      server:
        webflux:
          default-filters:
            - PreserveHostHeader
          routes:
            - id: user-service
              uri: lb://user-service
              predicates:
                - Path=/api/users/**,/api
              filters:
                - name: CircuitBreaker
                  args:
                    name: userServiceCircuitBreaker
                    fallbackUri: forward:/fallback/users

            - id: notification-service
              uri: lb://notification-service
              predicates:
                - Path=/api/notifications/**
              filters:
                - name: CircuitBreaker
                  args:
                    name: notificationServiceCircuitBreaker
                    fallbackUri: forward:/fallback/notifications

# параметры circuit breaker (читаются в CircuitBreakerConfiguration)
gateway:
  circuit-breaker:
    sliding-window-size: 10
    minimum-number-of-calls: 5
    failure-rate-threshold: 50
    wait-duration-in-open-state: 10s
    timeout: 5s
```

Адрес config-server задаётся переменной окружения `CONFIG_SERVER_URL` (по умолчанию `http://localhost:8888`, в Docker `http://config-server:8888`). Config-server должен быть запущен до шлюза, иначе шлюз не стартует.

Адрес Eureka приходит из общих настроек (`application.yml` и `application-docker.yml` на config-server).

## Circuit Breaker

На каждом маршруте включён circuit breaker (Resilience4j). Он работает так:

1. Пока доля неудачных вызовов ниже порога, цепь замкнута, запросы идут к сервису.
2. Когда порог превышен, цепь размыкается: запросы сразу получают fallback-ответ, не нагружая упавший сервис.
3. Через заданное время цепь пропускает несколько пробных запросов. При успехе она замыкается снова.

| Параметр                       | Значение   | Ключ в `api-gateway.yml`                         |
|--------------------------------|------------|--------------------------------------------------|
| таймаут запроса                | 5 с        | `gateway.circuit-breaker.timeout`                |
| окно статистики                | 10 вызовов | `gateway.circuit-breaker.sliding-window-size`    |
| минимум вызовов для оценки     | 5          | `gateway.circuit-breaker.minimum-number-of-calls`|
| порог неудач для размыкания    | 50%        | `gateway.circuit-breaker.failure-rate-threshold` |
| пауза перед пробными запросами | 10 с       | `gateway.circuit-breaker.wait-duration-in-open-state` |

Неудачей считается исключение или превышение таймаута (сервис не запущен, соединение отклонено, нет экземпляров в Eureka, сервис не ответил за 5 секунд). Ответы сервиса с кодами 4xx и 5xx шлюз передаёт клиенту как есть и неудачей не считает.

### Fallback

При недоступности сервиса клиент получает HTTP 503:

```json
{
  "status": 503,
  "error": "Service Unavailable",
  "service": "user-service",
  "message": "Сервис user-service временно недоступен. Повторите запрос позже.",
  "timestamp": "2026-12-12T12:00:00.123456"
}
```

Fallback работает для любого HTTP-метода (GET, POST, PUT, DELETE).

### Как проверить

1. `docker compose stop user-service`
2. Несколько раз выполни `GET http://localhost:8080/api/users`: придёт 503 с полем `"service": "user-service"`.
3. После пяти неудачных вызовов цепь размыкается, и ответы приходят мгновенно.
4. `docker compose start user-service`: после старта сервиса и его регистрации в Eureka (около минуты) шлюз снова отдаёт 200.

Те же шаги выполняет `bash scripts/smoke-test.sh --circuit-breaker` из корня репозитория.

## Тесты

```bash
mvn test
```

| Класс                    | Что проверяется                                                          | Docker   |
|--------------------------|--------------------------------------------------------------------------|----------|
| `FallbackControllerTest` | fallback-ответы 503 для user-service и notification-service, любой метод | не нужен |

Сквозная проверка шлюза вместе с остальными модулями: `bash scripts/smoke-test.sh` из корня репозитория.

## Структура проекта

```text
src/main/java/ru/rudnev/apigateway/
├── ApiGatewayApplication.java
├── config/
│   └── CircuitBreakerConfiguration     (параметры circuit breaker из настроек)
├── controller/
│   └── FallbackController              (ответы 503 при недоступности сервисов)
└── dto/
    └── FallbackResponse

src/main/resources/
└── application.yml                     (имя приложения и адрес config-server)

src/test/java/ru/rudnev/apigateway/
└── controller/
    └── FallbackControllerTest
```

## Health

`GET http://localhost:8080/actuator/health` возвращает состояние шлюза. Этот эндпоинт использует healthcheck в `docker-compose.yml`.