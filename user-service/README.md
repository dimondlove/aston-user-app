# user-service

REST API для управления пользователями на Spring Boot 4, Spring Data JPA и PostgreSQL. Один из микросервисов системы: регистрируется в Eureka, получает настройки от config-server и доступен клиентам через api-gateway. При создании или удалении пользователя отправляет событие в Apache Kafka, по которому `notification-service` рассылает email-уведомления.

Описание всей системы, схема взаимодействия модулей и запуск в Docker Compose: [корневой README](../README.md).

## Стек

- Java 17
- Spring Boot 4.0.11 (Web MVC, Data JPA, Validation, Actuator)
- Spring Cloud 2025.1.6 (Config Client, Netflix Eureka Client)
- Spring Kafka (Kafka Producer)
- Spring HATEOAS (ссылки в формате HAL)
- springdoc-openapi (Swagger UI)
- PostgreSQL 16
- JUnit 5, Mockito, MockMvc, Testcontainers

## Требования

- JDK 17+ и Maven 3.9+ (или IntelliJ IDEA со встроенным Maven), если сервис запускается из IDE
- Docker и Docker Compose (PostgreSQL, Kafka и интеграционные тесты)

## Роль в системе

```text
            клиент
              |
              v
        api-gateway :8080
              |  lb://user-service
              v
        user-service :8082 ------> PostgreSQL :5432
              |
              | события CREATED / DELETED
              v
        Apache Kafka (topic user-events) ------> notification-service
```

Порт сервиса: **8082**. Клиенты обращаются к API через шлюз (`http://localhost:8080/api/...`), напрямую сервис доступен на `http://localhost:8082`: это удобно для отладки и Swagger UI.

## Запуск

### В составе всей системы (Docker Compose)

Из корня репозитория:

```bash
docker compose up -d --build
```

Будут запущены все модули и инфраструктура. Подробности и проверка работы описаны в [корневом README](../README.md). Пересобрать и перезапустить только этот сервис:

```bash
docker compose up -d --build user-service
```

В контейнере сервис запускается с профилем `docker`: адрес БД и Kafka берутся из контейнерной сети (`postgres:5432`, `kafka:29092`).

### Из IDE (режим разработки)

1. Из корня репозитория запусти PostgreSQL и Kafka (топик `user-events` создаст контейнер `kafka-init`):

   ```bash
   docker compose up -d postgres kafka kafka-init
   ```

   Таблица `users` создаётся автоматически из `init.sql` (лежит в корне этого модуля) при первом запуске БД.

2. Запусти `discovery-server`, затем `config-server`.
3. Запусти `UserServiceApplication` из IDE или из папки модуля:

   ```bash
   mvn spring-boot:run
   ```

Сервис стартует на `http://localhost:8082` и появится в дашборде Eureka (http://localhost:8761).

Параметры подключения к PostgreSQL:

| Параметр | Значение     |
|----------|--------------|
| Хост     | localhost    |
| Порт     | 5432         |
| База     | user_service |
| Логин    | postgres     |
| Пароль   | postgres     |

## Конфигурация

Настройки сервиса хранятся на `config-server`. В самом проекте остаются только имя приложения и адрес config-server.

`src/main/resources/application.properties`:

```properties
spring.application.name=user-service
spring.config.import=configserver:${CONFIG_SERVER_URL:http://localhost:8888}
```

Адрес config-server можно переопределить переменной окружения `CONFIG_SERVER_URL` (по умолчанию `http://localhost:8888`, в Docker `http://config-server:8888`).

Остальные настройки лежат в `config-server`, в папке `configurations`:

`user-service.properties` (все режимы):

```properties
server.port=8082
# строить ссылки HATEOAS по адресу, с которым пришёл клиент (шлюз), а не по адресу сервиса
server.forward-headers-strategy=framework

spring.datasource.url=jdbc:postgresql://localhost:5432/user_service
spring.datasource.username=postgres
spring.datasource.password=postgres

spring.jpa.hibernate.ddl-auto=validate
spring.jpa.open-in-view=false
spring.jpa.properties.hibernate.format_sql=true

spring.kafka.bootstrap-servers=localhost:9092
spring.kafka.producer.key-serializer=org.apache.kafka.common.serialization.StringSerializer
spring.kafka.producer.value-serializer=org.springframework.kafka.support.serializer.JacksonJsonSerializer
app.kafka.topic.user-events=user-events

springdoc.api-docs.path=/v3/api-docs
springdoc.swagger-ui.path=/swagger-ui.html
springdoc.swagger-ui.operations-sorter=method
```

`user-service-docker.properties` (добавляется при профиле `docker`, переопределяет адреса):

```properties
spring.datasource.url=jdbc:postgresql://postgres:5432/user_service
spring.kafka.bootstrap-servers=kafka:29092
```

Общие настройки регистрации в Eureka лежат в `application.yml` и `application-docker.yml` на config-server.

Проверить, какие настройки получает сервис: `http://localhost:8888/user-service/default` (или `/docker`). Config-server должен быть запущен до сервиса, иначе `user-service` не стартует: это сознательное поведение.

## API

Базовый URL (через шлюз): `http://localhost:8080/api`. Напрямую к сервису: `http://localhost:8082/api`.

| Метод  | URL               | Описание                                   | Успех            | Ошибки        |
|--------|-------------------|--------------------------------------------|------------------|---------------|
| GET    | `/api`            | Корневой ресурс со ссылками на ресурсы     | 200              |               |
| GET    | `/api/users`      | Список всех пользователей                  | 200              |               |
| GET    | `/api/users/{id}` | Пользователь по id                         | 200              | 400, 404      |
| POST   | `/api/users`      | Создать пользователя                       | 201 + `Location` | 400, 409      |
| PUT    | `/api/users/{id}` | Обновить пользователя                      | 200              | 400, 404, 409 |
| DELETE | `/api/users/{id}` | Удалить пользователя                       | 204              | 404           |

Если `user-service` недоступен, шлюз возвращает 503 (см. раздел «Отказоустойчивость»).

### Тело запроса (POST и PUT)

```json
{
  "name": "Иван",
  "email": "ivan@mail.ru",
  "age": 25
}
```

| Поле  | Правила                                          |
|-------|--------------------------------------------------|
| name  | обязательное, до 100 символов                    |
| email | обязательное, корректный формат, до 150 символов |
| age   | обязательное, от 0 до 150                        |

Имя обрезается по краям, email приводится к нижнему регистру. Email должен быть уникальным.

### Ответ (один пользователь)

```json
{
  "id": 1,
  "name": "Иван",
  "email": "ivan@mail.ru",
  "age": 25,
  "createdAt": "2026-12-12T12:00:00.123456",
  "_links": {
    "self":  { "href": "http://localhost:8080/api/users/1" },
    "users": { "href": "http://localhost:8080/api/users" }
  }
}
```

Адреса в `_links` строятся по адресу, с которым пришёл клиент: при запросе через шлюз это порт 8080, при прямом обращении к сервису порт 8082.

### Ответ (список)

```json
{
  "_embedded": {
    "users": [
      {
        "id": 1,
        "name": "Иван",
        "email": "ivan@mail.ru",
        "age": 25,
        "createdAt": "2026-12-12T12:00:00.123456",
        "_links": {
          "self":  { "href": "http://localhost:8080/api/users/1" },
          "users": { "href": "http://localhost:8080/api/users" }
        }
      }
    ]
  },
  "_links": {
    "self": { "href": "http://localhost:8080/api/users" }
  }
}
```

Если пользователей нет, поле `_embedded` в ответе отсутствует.

### Формат ошибки

```json
{
  "status": 400,
  "error": "Bad Request",
  "message": "Ошибка валидации данных",
  "fieldErrors": {
    "email": "Некорректный формат email (пример: name@example.com)"
  },
  "timestamp": "2026-12-12T12:00:00.123456"
}
```

| Статус | Когда                                          |
|--------|------------------------------------------------|
| 400    | невалидные данные, сломанный JSON, id не число |
| 404    | пользователь не найден                         |
| 409    | email уже занят                                |

## Swagger / OpenAPI

Документация API генерируется библиотекой springdoc-openapi. Swagger UI доступен напрямую у сервиса (через шлюз он не проксируется):

| Что                         | URL                                      |
|-----------------------------|------------------------------------------|
| Swagger UI (тестирование)   | http://localhost:8082/swagger-ui.html    |
| Спецификация OpenAPI (JSON) | http://localhost:8082/v3/api-docs        |
| Спецификация OpenAPI (YAML) | http://localhost:8082/v3/api-docs.yaml   |

В Swagger UI можно изучить все эндпоинты, схемы запросов и ответов, коды ошибок и выполнить запросы кнопкой **Try it out**.

## HATEOAS

Ответы содержат ссылки в формате HAL (`application/hal+json`), по которым клиент может перемещаться по API.

| Ресурс            | Ссылки                                                                   |
|-------------------|--------------------------------------------------------------------------|
| `/api`            | `self`, `users`                                                          |
| `/api/users`      | `self` (и `self`, `users` у каждого пользователя в `_embedded.users`)    |
| `/api/users/{id}` | `self`, `users`                                                          |

Начать можно с `GET /api`, дальше переходить по ссылкам из `_links`. Адрес созданного пользователя также возвращается в заголовке `Location`.

## Kafka Producer

За отправку событий отвечает класс `UserEventProducerImpl` (интерфейс `UserEventProducer`). В качестве ключа сообщения используется email пользователя, топик `user-events`.

События отправляются в следующих случаях:

| Метод `UserService` | Событие Kafka           |
|---------------------|-------------------------|
| `create()`          | `CREATED`               |
| `delete()`          | `DELETED`               |
| `update()`          | событие не отправляется |

Формат событий:

```json
{
  "email": "ivan@mail.ru",
  "operation": "CREATED"
}
```

| Операция  | Описание                    |
|-----------|-----------------------------|
| `CREATED` | Пользователь успешно создан |
| `DELETED` | Пользователь удалён         |

Отправка выполняется после успешного commit транзакции БД. Если транзакция откатывается, событие не отправляется.

Важно: текущая реализация не гарантирует доставку события при недоступности Kafka после commit БД. Для гарантированной доставки в дальнейшем можно использовать Transactional Outbox Pattern.

Просмотреть события в топике (Docker):

```bash
docker compose exec kafka /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server kafka:29092 --topic user-events --from-beginning
```

## Отказоустойчивость

Запросы к сервису проходят через `api-gateway`, где настроен circuit breaker (Resilience4j):

- если `user-service` не отвечает или не успевает ответить за 5 секунд, шлюз возвращает ответ **503** с JSON-описанием;
- когда доля неудачных вызовов превышает 50% (после 5 вызовов), цепь размыкается и запросы сразу получают 503, не нагружая упавший сервис;
- через 10 секунд шлюз пропускает пробные запросы, и при успехе работа восстанавливается.

Пример ответа шлюза:

```json
{
  "status": 503,
  "error": "Service Unavailable",
  "service": "user-service",
  "message": "Сервис user-service временно недоступен. Повторите запрос позже.",
  "timestamp": "2026-12-12T12:00:00.123456"
}
```

Параметры circuit breaker лежат на config-server в `configurations/api-gateway.yml`. Ответы сервиса с ошибками 4xx и 5xx шлюз передаёт клиенту как есть.

## Тесты

```bash
mvn test
```

| Класс                       | Тип                                                                    | Docker   |
|-----------------------------|------------------------------------------------------------------------|----------|
| `UserControllerTest`        | API через MockMvc, сервис замокан                                      | не нужен |
| `ApiRootControllerTest`     | корневой ресурс API через MockMvc                                      | не нужен |
| `UserModelAssemblerTest`    | юнит-тест формирования ссылок HATEOAS                                  | не нужен |
| `UserServiceImplTest`       | юнит-тесты, Mockito                                                    | не нужен |
| `UserEventProducerImplTest` | юнит-тест, `KafkaTemplate` замокан                                     | не нужен |
| `UserApiIntegrationTest`    | сквозные тесты на PostgreSQL в Testcontainers (продюсер Kafka замокан) | **нужен** |

Тестовая БД поднимается и удаляется автоматически и не затрагивает БД из `docker-compose.yml`. Схема в ней создаётся из `init.sql`, перед каждым тестом таблица очищается.

Для тестов используется отдельный `src/test/resources/application.properties`: в нём отключены config-server и Eureka, поэтому тесты не требуют запущенной инфраструктуры. При сборке Docker-образа тесты не запускаются.

Проверка взаимодействия `user-service` с остальными модулями в контейнерах: `bash scripts/smoke-test.sh` из корня репозитория.

## Структура проекта

```text
src/main/java/ru/rudnev/userservice/
├── UserServiceApplication.java
├── assembler/
│   └── UserModelAssembler
├── config/
│   └── OpenApiConfig
├── controller/
│   ├── ApiRootController
│   └── UserController
├── dto/
│   ├── ApiError
│   ├── UserEvent
│   ├── UserRequest
│   └── UserResponse
├── entity/
│   └── UserEntity
├── enums/
│   └── UserEventType
├── exception/
│   ├── UserNotFoundException
│   ├── EmailAlreadyExistsException
│   └── GlobalExceptionHandler
├── mapper/
│   └── UserMapper
├── producer/
│   ├── UserEventProducer          (интерфейс)
│   └── impl/
│       └── UserEventProducerImpl  (реализация)
├── repository/
│   └── UserRepository
└── service/
    ├── UserService                (интерфейс)
    └── impl/
        └── UserServiceImpl        (реализация)

src/main/resources/
├── application.properties         (имя приложения и адрес config-server)
└── logback.xml

src/test/resources/
├── application.properties         (настройки тестов без config-server и Eureka)
└── logback-test.xml

init.sql                           (схема БД: используется compose и тестами)
```

Контроллер зависит от интерфейса `UserService`, реализацию подставляет Spring. Entity наружу не отдаётся: контроллер работает только с DTO.

## Логи

Пишутся в консоль (INFO и выше) и в файл `logs/user-service.log`. В файл также попадают SQL-запросы к БД. Настройка в `src/main/resources/logback.xml`. В Docker логи смотри командой `docker compose logs -f user-service`.

В логах Kafka Producer можно увидеть информацию об отправке событий и возможных ошибках.

## Health

`GET http://localhost:8082/actuator/health` возвращает состояние сервиса (включая соединение с БД). Этот эндпоинт использует healthcheck в `docker-compose.yml`.