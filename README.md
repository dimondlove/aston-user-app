# USER APP

Система состоит из пяти модулей. Вместе они реализуют паттерны API Gateway, Service Discovery, External Configuration, Circuit Breaker и событийное взаимодействие через Apache Kafka.

## Модули

| Модуль                 | Порт | Назначение                                                                  |
|------------------------|------|-----------------------------------------------------------------------------|
| `api-gateway`          | 8080 | единая точка входа: маршрутизация, балансировка, circuit breaker            |
| `user-service`         | 8082 | CRUD пользователей, HATEOAS, Swagger, отправка событий в Kafka              |
| `notification-service` | 8081 | приём событий из Kafka и отправка email, собственный REST API               |
| `discovery-server`     | 8761 | Eureka: реестр сервисов                                                     |
| `config-server`        | 8888 | Spring Cloud Config: внешняя конфигурация всех сервисов                     |

Подробности по сервисам: [user-service](user-service/README.md), [notification-service](notification-service/README.md).

Инфраструктура: PostgreSQL (порт 5432) и Apache Kafka (порт 9092) запускаются в Docker.

## Архитектура

```text
                              клиент
                                |
                                v
                        +---------------+
                        |  api-gateway  |   маршруты + circuit breaker
                        |     :8080     |
                        +-------+-------+
                                | lb://
                 +--------------+---------------+
                 v                              v
        +----------------+            +----------------------+
        |  user-service  |            | notification-service |
        |     :8082      |            |        :8081         |
        +--------+-------+            +----------+-----------+
                 |                               ^
                 | CREATED / DELETED             | user-events
                 v                               |
        +-----------------------------------------------+
        |           Apache Kafka (:9092)                |
        +-----------------------------------------------+

 api-gateway, user-service и notification-service регистрируются
 в discovery-server (Eureka, :8761) и берут настройки с config-server (:8888).
 user-service хранит данные в PostgreSQL (:5432),
 notification-service отправляет письма через SMTP.
```

### Реализованные паттерны

| Паттерн                | Реализация                                  | Где                                              |
|------------------------|---------------------------------------------|--------------------------------------------------|
| API Gateway            | Spring Cloud Gateway                        | `api-gateway`                                    |
| Service Discovery      | Netflix Eureka                              | `discovery-server`, клиенты во всех сервисах     |
| External Configuration | Spring Cloud Config                         | `config-server`, клиенты во всех сервисах        |
| Circuit Breaker        | Spring Cloud CircuitBreaker (Resilience4j)  | фильтр маршрутов в `api-gateway`                 |
| Event-driven           | Apache Kafka                                | `user-service` (producer), `notification-service` (consumer) |

## Структура репозитория

Каждый модуль является самостоятельным Maven-проектом со своим `pom.xml`.

```text
.
├── api-gateway/              шлюз (Spring Cloud Gateway)
├── config-server/            сервер конфигурации
│   └── src/main/resources/configurations/   настройки всех сервисов
├── discovery-server/         Eureka
├── notification-service/     уведомления
├── user-service/             пользователи
│   ├── docker-compose.yml    PostgreSQL и Kafka
│   └── init.sql              схема БД
├── .gitignore
└── README.md
```

## Требования

- JDK 17+
- Maven 3.9+ (или запуск из IntelliJ IDEA со встроенным Maven)
- Docker и Docker Compose (БД, Kafka и интеграционные тесты)
- Почтовый ящик с доступом к SMTP для реальной отправки писем (по умолчанию Gmail с паролем приложения)

## Быстрый старт

### 1. PostgreSQL и Kafka

Из папки `user-service`:

```bash
cd user-service
docker compose up -d
```

Создать топик (один раз):

```bash
docker exec -it kafka /opt/kafka/bin/kafka-topics.sh \
  --create \
  --topic user-events \
  --bootstrap-server localhost:9092 \
  --partitions 1 \
  --replication-factor 1
```

Таблица `users` создаётся автоматически из `init.sql` при первом запуске БД.

### 2. Почта

`notification-service` берёт логин и пароль почты из переменных окружения. Они не хранятся ни в репозитории, ни на config-server.

Windows PowerShell:

```powershell
$env:MAIL_USERNAME="your-email@gmail.com"
$env:MAIL_PASSWORD="your-app-password"
```

Linux/macOS:

```bash
export MAIL_USERNAME="your-email@gmail.com"
export MAIL_PASSWORD="your-app-password"
```

В IntelliJ IDEA переменные задаются в Run Configuration → Environment variables.

Для Gmail нужна двухэтапная аутентификация и пароль приложения (не обычный пароль аккаунта).

### 3. Запуск модулей

Порядок важен: сервисы при старте читают настройки с config-server и регистрируются в Eureka.

| №  | Модуль                 | Главный класс                      | Проверка                                                           |
|----|------------------------|------------------------------------|--------------------------------------------------------------------|
| 1  | `discovery-server`     | `DiscoveryServerApplication`       | http://localhost:8761 открывается                                  |
| 2  | `config-server`        | `ConfigServerApplication`          | http://localhost:8888/user-service/default отдаёт настройки        |
| 3  | `user-service`         | `UserServiceApplication`           | сервис появился в Eureka                                           |
| 4  | `notification-service` | `NotificationServiceApplication`   | сервис появился в Eureka                                           |
| 5  | `api-gateway`          | `ApiGatewayApplication`            | http://localhost:8080/api отдаёт ссылки на ресурсы                 |

Каждый модуль запускается из IntelliJ IDEA (зелёная стрелка у главного класса) или из его папки командой:

```bash
mvn spring-boot:run
```

Чтобы открыть все модули в IntelliJ IDEA одним окном: `File → Open` на корне репозитория, затем в панели Maven кнопка `+` и выбрать `pom.xml` каждого модуля.

### 4. Проверка

Все запросы отправляются на шлюз (порт 8080). Пример для HTTP-клиента IntelliJ (файл `requests.http`):

```http
### Точка входа (HATEOAS)
GET http://localhost:8080/api

### Создать пользователя (на email уйдёт письмо через Kafka)
POST http://localhost:8080/api/users
Content-Type: application/json

{"name": "Иван", "email": "ivan@mail.ru", "age": 25}

### Все пользователи
GET http://localhost:8080/api/users

### Удалить пользователя (на email уйдёт письмо об удалении)
DELETE http://localhost:8080/api/users/1

### Отправить уведомление напрямую, без Kafka
POST http://localhost:8080/api/notifications/send
Content-Type: application/json

{"email": "ivan@mail.ru", "operation": "CREATED"}
```

Для bash те же запросы выполняются через `curl`. В Windows PowerShell удобнее HTTP-клиент IntelliJ, потому что `curl` там является псевдонимом другой команды (используй `curl.exe`), а кавычки в JSON приходится экранировать.

## Адреса

| Что                                   | URL                                                  |
|---------------------------------------|------------------------------------------------------|
| API через шлюз                        | http://localhost:8080/api                            |
| Дашборд Eureka                        | http://localhost:8761                                |
| Настройки сервиса на config-server    | http://localhost:8888/{имя-сервиса}/default          |
| Swagger UI user-service               | http://localhost:8082/swagger-ui.html                |
| Swagger UI notification-service       | http://localhost:8081/swagger-ui.html                |
| OpenAPI user-service / notification   | http://localhost:8082/v3/api-docs, http://localhost:8081/v3/api-docs |

Swagger UI сервисов не проксируется через шлюз, он открывается напрямую на портах сервисов.

## API

Шлюз направляет запросы по путям:

| Путь через шлюз            | Куда направляется      |
|----------------------------|------------------------|
| `/api`, `/api/users/**`    | `user-service`         |
| `/api/notifications/**`    | `notification-service` |

### user-service

| Метод  | URL               | Описание                                | Успех            | Ошибки        |
|--------|-------------------|-----------------------------------------|------------------|---------------|
| GET    | `/api`            | корневой ресурс со ссылками HATEOAS     | 200              |               |
| GET    | `/api/users`      | список пользователей                    | 200              |               |
| GET    | `/api/users/{id}` | пользователь по id                      | 200              | 400, 404      |
| POST   | `/api/users`      | создать пользователя                    | 201 + `Location` | 400, 409      |
| PUT    | `/api/users/{id}` | обновить пользователя                   | 200              | 400, 404, 409 |
| DELETE | `/api/users/{id}` | удалить пользователя                    | 204              | 404           |

Ответы приходят в формате HAL со ссылками `_links`. Создание и удаление пользователя порождает событие в Kafka. Форматы запросов и ответов описаны в [README user-service](user-service/README.md).

### notification-service

| Метод | URL                          | Описание                              | Успех | Ошибки   |
|-------|------------------------------|---------------------------------------|-------|----------|
| POST  | `/api/notifications/send`    | отправить письмо без использования Kafka | 200 | 400, 500 |

Подробности в [README notification-service](notification-service/README.md).

## Как работают уведомления

1. Клиент создаёт или удаляет пользователя через шлюз.
2. `user-service` сохраняет изменения в PostgreSQL и после успешного commit отправляет событие `{"email": "...", "operation": "CREATED" | "DELETED"}` в топик `user-events` (ключ сообщения: email).
3. `notification-service` читает событие (consumer group `notification-group`), формирует письмо и отправляет его через SMTP.

Обновление пользователя событие не порождает.

## Конфигурация

Настройки сервисов хранятся на `config-server`, в профиле `native`: файлы лежат в `config-server/src/main/resources/configurations/`.

| Файл                      | Кому отдаётся                       | Что внутри                                                    |
|---------------------------|-------------------------------------|---------------------------------------------------------------|
| `application.yml`         | всем сервисам                       | регистрация в Eureka                                          |
| `user-service.properties` | `user-service`                      | порт, БД, JPA, Kafka producer, Swagger                        |
| `notification-service.yml`| `notification-service`              | порт, Kafka consumer, SMTP-сервер, Swagger                    |
| `api-gateway.yml`         | `api-gateway`                       | порт, маршруты, параметры circuit breaker                     |

В самом сервисе остаются только имя приложения и адрес config-server (`spring.config.import`). Сервис без доступного config-server не стартует: это сознательное поведение.

Чтобы изменить настройку, поправь файл в `config-server`, перезапусти `config-server`, затем нужный сервис.

### Переменные окружения

| Переменная          | Кому нужна             | Значение по умолчанию     | Описание                    |
|---------------------|------------------------|---------------------------|-----------------------------|
| `CONFIG_SERVER_URL` | сервисы и шлюз         | `http://localhost:8888`   | адрес config-server         |
| `MAIL_USERNAME`     | `notification-service` | нет, обязательна          | email отправителя           |
| `MAIL_PASSWORD`     | `notification-service` | нет, обязательна          | пароль приложения           |

## Отказоустойчивость

На маршрутах шлюза включён circuit breaker (Resilience4j). Если сервис не отвечает или не успевает ответить, клиент получает ответ **503** с JSON-описанием вместо зависшего запроса.

| Параметр                       | Значение |
|--------------------------------|----------|
| таймаут запроса                | 5 с      |
| окно статистики                | 10 вызовов |
| минимум вызовов для оценки     | 5        |
| порог неудач для размыкания    | 50%      |
| пауза перед пробными запросами | 10 с     |

Параметры лежат в `config-server/.../configurations/api-gateway.yml`.

Как проверить:

1. Останови `user-service`.
2. Несколько раз выполни `GET http://localhost:8080/api/users`: придёт 503 с полем `"service": "user-service"`.
3. После пяти неудачных вызовов цепь размыкается, и ответы приходят мгновенно.
4. Запусти `user-service` снова: через 10 секунд шлюз пропустит пробные запросы, и работа восстановится.

## Тесты

В каждом модуле запускаются из его папки командой `mvn test` или из IntelliJ IDEA.

| Модуль                 | Что проверяется                                                                                   | Docker   |
|------------------------|---------------------------------------------------------------------------------------------------|----------|
| `user-service`         | контроллеры (MockMvc), сервис (Mockito), ссылки HATEOAS, продюсер Kafka                          | не нужен |
| `user-service`         | сквозные тесты API на PostgreSQL (Testcontainers)                                                 | **нужен** |
| `notification-service` | интеграционные тесты: Kafka (Testcontainers) и тестовый SMTP (GreenMail)                          | **нужен** |
| `api-gateway`          | fallback-контроллер шлюза                                                                         | не нужен |
| `discovery-server`, `config-server` | запуск контекста приложения                                                          | не нужен |

Тестам не нужны запущенные config-server и Eureka: в тестовых ресурсах сервисов они отключены. Тестовые БД и Kafka поднимаются в отдельных контейнерах и не затрагивают инфраструктуру из `docker-compose.yml`.

## Остановка

Из папки `user-service`:

```bash
docker compose stop     # остановить БД и Kafka, данные сохраняются
docker compose start    # запустить снова
docker compose down     # удалить контейнеры, данные остаются в томах
```

Полный сброс БД и Kafka (данные будут удалены):

```bash
docker compose down -v
docker compose up -d
```

Скрипт `init.sql` выполняется только при первом запуске с пустым томом. После сброса топик `user-events` нужно создать заново.

Spring-модули останавливаются остановкой процессов в IDE или `Ctrl+C`.

## Частые проблемы

| Симптом                                                                                              | Причина и решение                                                                                                                  |
|------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------|
| `Unable to load config data from 'configserver:...'`, `Incorrect ConfigDataLocationResolver chosen`   | в `pom.xml` сервиса нет `spring-cloud-starter-config` (или он не подтянулся, нажми Reload All Maven Projects)                     |
| ошибка соединения с `localhost:8888` при старте                                                      | не запущен `config-server`                                                                                                         |
| сервис не появляется в Eureka                                                                        | нет зависимости `spring-cloud-starter-netflix-eureka-client` или не запущен `discovery-server`; подожди 5-30 секунд               |
| шлюз отвечает 503                                                                                    | целевой сервис недоступен или цепь разомкнута, подожди 10 секунд после восстановления сервиса                                      |
| письмо не приходит                                                                                   | не заданы `MAIL_USERNAME` и `MAIL_PASSWORD`, или для Gmail используется не пароль приложения; смотри логи `notification-service`   |
| событие не доходит до `notification-service`                                                         | не создан топик `user-events` или не запущена Kafka (`docker compose ps`)                                                          |
| интеграционные тесты падают с ошибкой Docker                                                         | Docker не запущен                                                                                                                  |
| ссылки `_links` ведут на порт 8082, а не 8080                                                        | запрос шёл мимо шлюза, либо в `user-service.properties` нет `server.forward-headers-strategy=framework`                            |
| `Port 8080 is already in use`                                                                        | занят порт, часто это старая копия `user-service` с прежней настройкой порта                                                       |

## Ограничения

- Событие в Kafka отправляется после commit транзакции БД. Если Kafka в этот момент недоступна, событие теряется. Для гарантированной доставки подходит Transactional Outbox.
- Пароль БД лежит открытым текстом в конфигурации на `config-server` (допустимо для разработки). Для боевого окружения Config Server умеет шифровать значения (`{cipher}`).
- Конфигурации лежат внутри `config-server` (classpath). Для реального окружения их обычно выносят в отдельный Git-репозиторий.
- Eureka и config-server запущены в единственном экземпляре, без отказоустойчивости.
- Сами приложения запускаются вручную, в Docker Compose работают только PostgreSQL и Kafka.