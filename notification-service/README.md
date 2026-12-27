# notification-service

Микросервис для отправки email-уведомлений пользователям при создании или удалении аккаунта.

Получает события от `user-service` через Apache Kafka, обрабатывает их и отправляет электронные письма. Также предоставляет собственный REST API для отправки уведомлений без использования Kafka. Регистрируется в Eureka, получает настройки от config-server и доступен клиентам через api-gateway.

Описание всей системы, схема взаимодействия модулей и запуск в Docker Compose: [корневой README](../README.md).

## Стек

- Java 17
- Spring Boot 4.0.11 (Web, Validation, Actuator)
- Spring Cloud 2025.1.6 (Config Client, Netflix Eureka Client)
- Spring Kafka (Kafka Consumer)
- Spring Boot Starter Mail
- springdoc-openapi (Swagger UI)
- Apache Kafka
- SMTP: в Docker Mailpit, при необходимости Gmail
- JUnit 5, Testcontainers, GreenMail, Awaitility

## Требования

- JDK 17+ и Maven 3.9+ (или IntelliJ IDEA со встроенным Maven), если сервис запускается из IDE
- Docker и Docker Compose (Kafka, Mailpit и интеграционные тесты)
- Для реальной отправки писем: почтовый ящик с доступом к SMTP

## Роль в системе

```text
        user-service
             |
             | события CREATED / DELETED
             v
       Apache Kafka (topic user-events)
             |
             v
     notification-service :8081 ------> SMTP (в Docker: Mailpit :8025) ------> email пользователя
             ^
             | REST /api/notifications/send
        api-gateway :8080
```

Порт сервиса: **8081**. REST API доступен клиентам через шлюз (`http://localhost:8080/api/notifications/...`), напрямую сервис доступен на `http://localhost:8081`.

Внутри сервиса:

```text
 UserEventListener ----+
                       +--> NotificationService --> EmailService --> SMTP
 NotificationController+
```

## Запуск

### В составе всей системы (Docker Compose)

Из корня репозитория:

```bash
docker compose up -d --build
```

Будут запущены все модули и инфраструктура. Подробности и проверка работы описаны в [корневом README](../README.md). Пересобрать и перезапустить только этот сервис:

```bash
docker compose up -d --build notification-service
```

В контейнере сервис запускается с профилем `docker`: Kafka берётся из контейнерной сети (`kafka:29092`), а письма отправляются на **Mailpit** и не уходят реальным получателям. Перехваченные письма видны в браузере: http://localhost:8025.

### Из IDE (режим разработки)

1. Из корня репозитория запусти Kafka (топик `user-events` создаст контейнер `kafka-init`):

   ```bash
   docker compose up -d kafka kafka-init
   ```

2. Запусти `discovery-server`, затем `config-server`.
3. Задай переменные окружения `MAIL_USERNAME` и `MAIL_PASSWORD` (в IntelliJ IDEA: Run Configuration → Environment variables).
4. Запусти `NotificationServiceApplication` из IDE или из папки модуля:

   ```bash
   mvn spring-boot:run
   ```

Сервис стартует на `http://localhost:8081` и появится в дашборде Eureka (http://localhost:8761). В этом режиме письма отправляются через SMTP-сервер из настроек (по умолчанию Gmail).

## Kafka Consumer

Микросервис подписан на Kafka Topic `user-events`, Consumer Group `notification-group`. При получении сообщения Kafka Consumer преобразует JSON в объект `UserEvent` и передаёт его в `NotificationService`.

### Формат входящего сообщения

Создание пользователя:

```json
{
  "email": "ivan@mail.ru",
  "operation": "CREATED"
}
```

Удаление пользователя:

```json
{
  "email": "ivan@mail.ru",
  "operation": "DELETED"
}
```

Поддерживаемые операции:

| Операция  | Описание          |
|-----------|-------------------|
| `CREATED` | Создание аккаунта |
| `DELETED` | Удаление аккаунта |

### Обработка событий

В зависимости от операции отправляется соответствующее письмо.

| Операция  | Тема письма          | Текст письма                                                    |
|-----------|----------------------|-----------------------------------------------------------------|
| `CREATED` | Регистрация аккаунта | Здравствуйте! Ваш аккаунт на сайте Ваш сайт был успешно создан. |
| `DELETED` | Удаление аккаунта    | Здравствуйте! Ваш аккаунт был удалён.                           |

За получение сообщений отвечает `UserEventListener`, за формирование уведомлений `NotificationService`, за непосредственную отправку писем `EmailService`.

## REST API

Базовый URL (через шлюз): `http://localhost:8080/api/notifications`. Напрямую к сервису: `http://localhost:8081/api/notifications`.

### Отправка уведомления

```http
POST /api/notifications/send
```

Отправляет электронное письмо пользователю без использования Kafka.

Запрос:

```http
POST http://localhost:8080/api/notifications/send
Content-Type: application/json
```

Тело запроса (создание аккаунта):

```json
{
  "email": "ivan@mail.ru",
  "operation": "CREATED"
}
```

Для удаления аккаунта передаётся `"operation": "DELETED"`.

Ответ:

```json
{
  "message": "Notification successfully sent"
}
```

### Валидация

Для входящего запроса используются Jakarta Validation.

| Поле      | Правила                               |
|-----------|---------------------------------------|
| email     | обязательное, корректный формат email |
| operation | обязательное, `CREATED` или `DELETED` |

При некорректных данных возвращается HTTP 400, при ошибке отправки письма HTTP 500. Если `notification-service` недоступен, шлюз возвращает 503 (см. раздел «Отказоустойчивость»).

## Swagger / OpenAPI

Документация API генерируется библиотекой springdoc-openapi. Swagger UI доступен напрямую у сервиса (через шлюз он не проксируется):

| Что                         | URL                                      |
|-----------------------------|------------------------------------------|
| Swagger UI (тестирование)   | http://localhost:8081/swagger-ui.html    |
| Спецификация OpenAPI (JSON) | http://localhost:8081/v3/api-docs        |
| Спецификация OpenAPI (YAML) | http://localhost:8081/v3/api-docs.yaml   |

В Swagger UI можно изучить схему запроса, коды ответов и выполнить запрос кнопкой **Try it out**.

> **Внимание:** запрос из Swagger UI отправляет письмо через настроенный SMTP-сервер. В Docker это Mailpit, при запуске из IDE с Gmail это настоящее письмо: для проверки используй свой email.

## Конфигурация

Настройки сервиса хранятся на `config-server`. В самом проекте остаются только имя приложения, адрес config-server и учётные данные почты.

`src/main/resources/application.yml`:

```yaml
spring:
  application:
    name: notification-service
  config:
    import: configserver:${CONFIG_SERVER_URL:http://localhost:8888}
  mail:
    username: ${MAIL_USERNAME}
    password: ${MAIL_PASSWORD}
```

Логин и пароль почты намеренно не хранятся на config-server: они берутся из переменных окружения.

Остальные настройки лежат в `config-server`, в папке `configurations`:

`notification-service.yml` (все режимы):

```yaml
server:
  port: 8081

spring:
  kafka:
    bootstrap-servers: localhost:9092
    consumer:
      group-id: notification-group
      auto-offset-reset: earliest
      enable-auto-commit: false
  mail:
    host: smtp.gmail.com
    port: 587
    properties:
      mail:
        smtp:
          auth: true
          starttls:
            enable: true
            required: true
        transport:
          protocol: smtp

app:
  kafka:
    topic:
      user-events: user-events

springdoc:
  api-docs:
    path: /v3/api-docs
  swagger-ui:
    path: /swagger-ui.html

logging:
  level:
    ru.rudnev.notificationservice: INFO
    org.springframework.kafka: INFO
```

`notification-service-docker.yml` (добавляется при профиле `docker`, переопределяет адреса и SMTP):

```yaml
spring:
  kafka:
    bootstrap-servers: kafka:29092
  mail:
    host: mailpit
    port: 1025
    properties:
      mail:
        smtp:
          auth: false
          starttls:
            enable: false
            required: false

management:
  health:
    mail:
      enabled: false
```

Проверка соединения с SMTP отключена в `management.health`, чтобы недоступный почтовый сервер не делал сервис `unhealthy`.

Проверить, какие настройки получает сервис: `http://localhost:8888/notification-service/default` (или `/docker`). Config-server должен быть запущен до сервиса, иначе `notification-service` не стартует: это сознательное поведение.

### Переменные окружения

| Переменная          | Значение по умолчанию / пример                  | Описание                       |
|---------------------|-------------------------------------------------|--------------------------------|
| `CONFIG_SERVER_URL` | `http://localhost:8888` (в Docker `http://config-server:8888`) | Адрес config-server |
| `MAIL_USERNAME`     | `your-email@gmail.com` (в Docker `notifications@example.com`)  | Email отправителя   |
| `MAIL_PASSWORD`     | `your-app-password` (в Docker `not-used`)       | Пароль приложения              |

В Docker значения `MAIL_*` по умолчанию подходят, потому что Mailpit не требует авторизации. Свои значения задаются в файле `.env` в корне репозитория (образец: `.env.example`).

### Реальная отправка писем (Gmail)

Для отправки писем через Gmail необходимо:

1. Включить двухэтапную аутентификацию Google.
2. Создать пароль приложения.
3. Использовать пароль приложения вместо обычного пароля аккаунта.

При запуске из IDE достаточно задать `MAIL_USERNAME` и `MAIL_PASSWORD`. Чтобы отправлять настоящие письма из Docker, замени блок `mail` в `notification-service-docker.yml` на настройки Gmail из `notification-service.yml`, создай `.env` с `MAIL_USERNAME` и `MAIL_PASSWORD`, затем:

```bash
docker compose up -d --build config-server
docker compose restart notification-service
```

Не храни логин и пароль в конфигурационных файлах и не загружай их в Git.

Установка переменных окружения:

```bash
# Linux/macOS
export MAIL_USERNAME="your-email@gmail.com"
export MAIL_PASSWORD="your-app-password"
```

```powershell
# Windows PowerShell
$env:MAIL_USERNAME="your-email@gmail.com"
$env:MAIL_PASSWORD="your-app-password"
```

## Отказоустойчивость

Запросы к REST API проходят через `api-gateway`, где настроен circuit breaker (Resilience4j):

- если `notification-service` не отвечает или не успевает ответить за 5 секунд, шлюз возвращает ответ **503** с JSON-описанием;
- когда доля неудачных вызовов превышает 50% (после 5 вызовов), цепь размыкается и запросы сразу получают 503;
- через 10 секунд шлюз пропускает пробные запросы, и при успехе работа восстанавливается.

Пример ответа шлюза:

```json
{
  "status": 503,
  "error": "Service Unavailable",
  "service": "notification-service",
  "message": "Сервис notification-service временно недоступен. Повторите запрос позже.",
  "timestamp": "2026-12-12T12:00:00.123456"
}
```

Это относится только к REST API. Обработка событий из Kafka от шлюза не зависит.

## Проверка работы Kafka

Запросы в этом разделе выполняются из корня репозитория, когда система запущена в Docker.

Просмотр сообщений в топике `user-events`:

```bash
docker compose exec kafka /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server kafka:29092 --topic user-events --from-beginning
```

Отправка тестового сообщения вручную:

```bash
docker compose exec -it kafka /opt/kafka/bin/kafka-console-producer.sh \
  --bootstrap-server kafka:29092 --topic user-events
```

Сообщения вводятся по одному в строке:

```json
{"email":"ivan@mail.ru","operation":"CREATED"}
{"email":"ivan@mail.ru","operation":"DELETED"}
```

После получения сообщения `notification-service` отправляет письмо. Перехваченные письма видны в Mailpit: http://localhost:8025.

## Тесты

```bash
mvn test
```

Для интеграционных тестов необходим Docker, поскольку Kafka запускается автоматически через Testcontainers.

Для тестов используется отдельный `src/test/resources/application.yml`: в нём отключены config-server и Eureka, поэтому тесты не требуют запущенной инфраструктуры. Адреса Kafka и SMTP подставляются в тесте динамически. При сборке Docker-образа тесты не запускаются.

### Используемые инструменты

| Инструмент       | Назначение                                   |
|------------------|----------------------------------------------|
| JUnit 5          | Запуск тестов                                |
| Spring Boot Test | Тестирование Spring-приложения               |
| Testcontainers   | Запуск Kafka в Docker                        |
| GreenMail        | Тестовый SMTP-сервер                         |
| Awaitility       | Ожидание асинхронной обработки Kafka-событий |

### NotificationIntegrationTest

| Тест                                         | Проверка                                               |
|----------------------------------------------|--------------------------------------------------------|
| `shouldSendEmailWhenUserCreatedThroughKafka` | Получение события `CREATED` и отправка письма          |
| `shouldSendEmailWhenUserDeletedThroughKafka` | Получение события `DELETED` и отправка письма          |
| `shouldSendEmailThroughRestApi`              | Отправка письма через REST API                         |
| `shouldReturnBadRequestForInvalidEmail`      | Проверка валидации email                               |
| `shouldExposeOpenApiDocumentation`           | Доступность OpenAPI-спецификации с описанием эндпоинта |

GreenMail используется вместо реального почтового сервера, поэтому тесты не отправляют настоящие письма. Testcontainers запускает отдельный экземпляр Kafka, и тестовая инфраструктура удаляется после выполнения тестов.

Проверка взаимодействия `notification-service` с остальными модулями в контейнерах: `bash scripts/smoke-test.sh` из корня репозитория.

## Структура проекта

```text
src/main/java/ru/rudnev/notificationservice/
│
├── NotificationServiceApplication.java
│
├── config/
│   ├── KafkaConsumerConfig.java
│   └── OpenApiConfig.java
│
├── controller/
│   └── NotificationController.java
│
├── dto/
│   ├── NotificationRequest.java
│   └── UserEvent.java
│
├── enums/
│   └── UserEventType.java
│
├── exception/
│   └── GlobalExceptionHandler.java
│
├── listener/
│   └── UserEventListener.java
│
└── service/
    ├── EmailService.java              (интерфейс)
    ├── NotificationService.java       (интерфейс)
    └── impl/
        ├── EmailServiceImpl.java
        └── NotificationServiceImpl.java

src/main/resources/
└── application.yml                    (имя приложения, адрес config-server, учётные данные почты)

src/test/java/ru/rudnev/notificationservice/
└── integration/
    └── NotificationIntegrationTest.java

src/test/resources/
└── application.yml                    (настройки тестов без config-server и Eureka)
```

## Обработка ошибок

- Ошибки валидации REST-запросов возвращают HTTP 400.
- Ошибки отправки email логируются и передаются обратно в Kafka Listener.
- При ошибке обработки Kafka-сообщения оно не должно подтверждаться как успешно обработанное.
- Если сервис недоступен, REST-запросы через шлюз получают HTTP 503 (circuit breaker на `api-gateway`).


## Health

`GET http://localhost:8081/actuator/health` возвращает состояние сервиса. Этот эндпоинт использует healthcheck в `docker-compose.yml`.

## Логи

Настроены через Spring Boot (уровни в `notification-service.yml` на config-server). В Docker логи смотри командой `docker compose logs -f notification-service`.