# Микросервисная система управления пользователями

Система состоит из пяти модулей. Вместе они реализуют паттерны API Gateway, Service Discovery, External Configuration, Circuit Breaker и событийное взаимодействие через Apache Kafka. Вся система разворачивается одной командой через Docker Compose.

## Модули

| Модуль                 | Порт | Назначение                                                                  |
|------------------------|------|-----------------------------------------------------------------------------|
| `api-gateway`          | 8080 | единая точка входа: маршрутизация, балансировка, circuit breaker            |
| `user-service`         | 8082 | CRUD пользователей, HATEOAS, Swagger, отправка событий в Kafka              |
| `notification-service` | 8081 | приём событий из Kafka и отправка email, собственный REST API               |
| `discovery-server`     | 8761 | Eureka: реестр сервисов                                                     |
| `config-server`        | 8888 | Spring Cloud Config: внешняя конфигурация всех сервисов                     |

Подробности по модулям: [api-gateway](api-gateway/README.md), [user-service](user-service/README.md), [notification-service](notification-service/README.md), [discovery-server](discovery-server/README.md), [config-server](config-server/README.md).

Инфраструктура в Docker Compose:

| Контейнер  | Порт       | Назначение                                                      |
|------------|------------|-----------------------------------------------------------------|
| PostgreSQL | 5432       | база данных `user-service`                                      |
| Kafka      | 9092       | брокер сообщений (для контейнеров внутри сети: `kafka:29092`)   |
| Mailpit    | 8025       | тестовый SMTP-сервер с веб-интерфейсом: перехватывает письма    |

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
 notification-service отправляет письма через SMTP (в Docker: Mailpit).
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
│   └── init.sql              схема БД
├── docker/
│   └── Dockerfile            общий Dockerfile для всех модулей
├── scripts/
│   └── smoke-test.sh         проверка взаимодействия сервисов
├── docker-compose.yml        вся система целиком
├── .env.example              пример переменных окружения
├── .dockerignore
├── .gitattributes
├── .gitignore
└── README.md
```

## Требования

- Docker и Docker Compose v2, для всей системы нужно около 6 ГБ памяти (Docker Desktop → Settings → Resources)
- Git Bash (входит в Git for Windows) или любая bash-оболочка для скрипта проверки
- Для запуска из IDE дополнительно: JDK 17+ и Maven 3.9+ (или встроенный Maven IntelliJ IDEA)

## Быстрый старт (Docker Compose)

Все команды выполняются из корня репозитория. Приложения, запущенные из IDE, нужно остановить: они занимают те же порты.

### 1. Запуск

```bash
docker compose up -d --build
```

Первый запуск собирает пять образов (Maven скачивает зависимости) и занимает 5-10 минут. Следующие запуски используют кэш. Система стартует по цепочке и становится готовой примерно за 2-3 минуты:

1. PostgreSQL и Kafka; контейнер `kafka-init` создаёт топик `user-events` и завершается
2. `discovery-server` и `config-server`
3. `user-service` и `notification-service`
4. `api-gateway`

Порядок обеспечивают healthcheck и `depends_on` в `docker-compose.yml`.

### 2. Состояние

```bash
docker compose ps
```

Все сервисы должны быть `healthy`. Контейнер `kafka-init` в статусе `Exited (0)`: это нормально, он выполнил свою задачу.

### 3. Проверка

```bash
bash scripts/smoke-test.sh
```

Подробнее в разделе «Проверка взаимодействия сервисов».

### 4. Остановка

```bash
docker compose stop      # остановить, данные сохраняются
docker compose start     # запустить снова
docker compose down      # удалить контейнеры, данные остаются в томах
docker compose down -v   # удалить контейнеры и данные (БД и Kafka)
```

Скрипт `init.sql` выполняется только при первом запуске с пустым томом PostgreSQL. Чтобы пересоздать БД, используй `docker compose down -v`.

## Проверка взаимодействия сервисов

### Автоматически

### Автоматически

```bash
bash scripts/smoke-test.sh                      # основные проверки
bash scripts/smoke-test.sh --circuit-breaker    # + остановка user-service, проверка fallback шлюза
bash scripts/smoke-test.sh --kafka-resilience   # + остановка notification-service, события не теряются
bash scripts/smoke-test.sh --all                # все проверки
```

Скрипт последовательно проверяет:

| №  | Что проверяется                                                                              | Паттерн / связь                    |
|----|----------------------------------------------------------------------------------------------|------------------------------------|
| 1  | шлюз запущен                                                                                 | -                                  |
| 2  | `api-gateway`, `user-service`, `notification-service` зарегистрированы в Eureka               | Service Discovery                  |
| 3  | config-server отдаёт настройки профиля `docker` (БД `postgres`, SMTP `mailpit`)               | External Configuration             |
| 4  | `GET /api` через шлюз доходит до `user-service`, ссылки HATEOAS указывают на шлюз            | API Gateway, lb:// через Eureka    |
| 5  | создание пользователя (201), дубликат email (409), невалидные данные (400), чтение по id      | `user-service` + PostgreSQL        |
| 6  | после создания в Mailpit приходит письмо                                                     | Kafka → `notification-service` → SMTP |
| 7  | после удаления пользователя (204, затем 404) приходит второе письмо                          | то же для события `DELETED`        |
| 8  | `POST /api/notifications/send` через шлюз отправляет письмо                                  | REST API `notification-service`    |
| 9  | с ключом `--circuit-breaker`: при остановленном `user-service` шлюз отвечает 503 (fallback)   | Circuit Breaker                    |
| 10 | с ключом `--circuit-breaker`: после запуска `user-service` шлюз снова отдаёт 200             | восстановление цепи                |
| 11 | с ключом `--kafka-resilience`: пока `notification-service` остановлен, пользователь создаётся (201), а после запуска сервис дочитывает событие из Kafka и отправляет письмо | асинхронная связь через Kafka |

Для проверки используется уникальный email (`smoke-<время>@example.com`), поэтому скрипт можно запускать повторно. Код возврата 0 означает, что все проверки пройдены.

### Вручную

1. **Eureka:** http://localhost:8761, в списке три приложения: `API-GATEWAY`, `USER-SERVICE`, `NOTIFICATION-SERVICE`.
2. **Config-server:** http://localhost:8888/user-service/docker, в ответе `jdbc:postgresql://postgres:5432/user_service`.
3. **Создание пользователя через шлюз:**

   ```http
   POST http://localhost:8080/api/users
   Content-Type: application/json

   {"name": "Иван", "email": "ivan@mail.ru", "age": 25}
   ```

4. **Письмо:** http://localhost:8025, в Mailpit появилось письмо «Регистрация аккаунта» для `ivan@mail.ru`.
5. **Событие в Kafka:**

   ```bash
   docker compose exec kafka /opt/kafka/bin/kafka-console-consumer.sh \
     --bootstrap-server kafka:29092 --topic user-events --from-beginning
   ```

6. **Данные в БД:**

   ```bash
   docker compose exec postgres psql -U postgres -d user_service -c "select id, name, email from users;"
   ```

7. **Удаление:** `DELETE http://localhost:8080/api/users/1`, в Mailpit появляется письмо «Удаление аккаунта».

## Адреса

| Что                                   | URL                                                  |
|---------------------------------------|------------------------------------------------------|
| API через шлюз                        | http://localhost:8080/api                            |
| Дашборд Eureka                        | http://localhost:8761                                |
| Настройки сервиса на config-server    | http://localhost:8888/{имя-сервиса}/default (или `/docker`) |
| Письма (Mailpit)                      | http://localhost:8025                                |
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

| Метод | URL                          | Описание                                  | Успех | Ошибки   |
|-------|------------------------------|-------------------------------------------|-------|----------|
| POST  | `/api/notifications/send`    | отправить письмо без использования Kafka  | 200   | 400, 500 |

Подробности в [README notification-service](notification-service/README.md).

## Как работают уведомления

1. Клиент создаёт или удаляет пользователя через шлюз.
2. `user-service` сохраняет изменения в PostgreSQL и после успешного commit отправляет событие `{"email": "...", "operation": "CREATED" | "DELETED"}` в топик `user-events` (ключ сообщения: email).
3. `notification-service` читает событие (consumer group `notification-group`), формирует письмо и отправляет его через SMTP.

Обновление пользователя событие не порождает.

## Конфигурация

Настройки сервисов хранятся на `config-server`, в профиле `native`: файлы лежат в `config-server/src/main/resources/configurations/` и входят в его образ.

| Файл                              | Кому отдаётся                       | Что внутри                                                    |
|-----------------------------------|-------------------------------------|---------------------------------------------------------------|
| `application.yml`                 | всем сервисам                       | регистрация в Eureka (адреса `localhost`)                     |
| `user-service.properties`         | `user-service`                      | порт, БД, JPA, Kafka producer, Swagger                        |
| `notification-service.yml`        | `notification-service`              | порт, Kafka consumer, SMTP-сервер, Swagger                    |
| `api-gateway.yml`                 | `api-gateway`                       | порт, маршруты, параметры circuit breaker                     |
| `application-docker.yml`          | всем сервисам, профиль `docker`     | адрес Eureka `discovery-server`, ускоренное обновление реестра |
| `user-service-docker.properties`  | `user-service`, профиль `docker`    | БД `postgres:5432`, Kafka `kafka:29092`                       |
| `notification-service-docker.yml` | `notification-service`, профиль `docker` | Kafka `kafka:29092`, SMTP `mailpit:1025`                 |

### Профили

- **Без профиля** (запуск из IDE): адреса `localhost`.
- **Профиль `docker`** (контейнеры): `docker-compose.yml` запускает сервисы с `SPRING_PROFILES_ACTIVE=docker`, config-server добавляет к обычным настройкам файлы `*-docker.*`. Они переопределяют только адреса: контейнеры обращаются друг к другу по именам сервисов.

В самом сервисе остаются только имя приложения и адрес config-server (`spring.config.import`). Сервис без доступного config-server не стартует: это сознательное поведение, в Docker его обеспечивает `depends_on`.

Чтобы изменить настройку, поправь файл в `config-server`, пересобери и перезапусти его, затем перезапусти нужный сервис:

```bash
docker compose up -d --build config-server
docker compose restart user-service
```

### Переменные окружения

| Переменная          | Кому нужна             | Значение по умолчанию                      | Описание                                  |
|---------------------|------------------------|--------------------------------------------|-------------------------------------------|
| `CONFIG_SERVER_URL` | сервисы и шлюз         | `http://localhost:8888` (в Docker: `http://config-server:8888`) | адрес config-server |
| `MAIL_USERNAME`     | `notification-service` | в Docker: `notifications@example.com`      | email отправителя                         |
| `MAIL_PASSWORD`     | `notification-service` | в Docker: `not-used`                       | пароль приложения                         |

В Docker значения `MAIL_*` по умолчанию подходят, потому что Mailpit не требует авторизации. Свои значения задаются в файле `.env` (образец: `.env.example`).

### Настоящий SMTP в Docker

По умолчанию письма перехватывает Mailpit. Чтобы отправлять настоящие письма (например, через Gmail):

1. Создай `.env` из `.env.example` и впиши `MAIL_USERNAME` и `MAIL_PASSWORD` (для Gmail нужна двухэтапная аутентификация и пароль приложения).
2. В `config-server/.../configurations/notification-service-docker.yml` замени блок `mail`:

   ```yaml
   spring:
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
   ```

3. Пересобери config-server и перезапусти сервис:

   ```bash
   docker compose up -d --build config-server
   docker compose up -d notification-service
   docker compose restart notification-service
   ```

Файл `.env` не попадает в Git (он в `.gitignore`).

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

Как проверить в Docker:

1. `docker compose stop user-service`
2. Несколько раз выполни `GET http://localhost:8080/api/users`: придёт 503 с полем `"service": "user-service"`.
3. После пяти неудачных вызовов цепь размыкается, и ответы приходят мгновенно.
4. `docker compose start user-service`: через 10 секунд шлюз пропустит пробные запросы, и работа восстановится (после старта сервиса и его регистрации в Eureka, около минуты).

Те же шаги выполняет `bash scripts/smoke-test.sh --circuit-breaker`.

## Тесты

В каждом модуле запускаются из его папки командой `mvn test` или из IntelliJ IDEA.

| Модуль                 | Что проверяется                                                                                   | Docker   |
|------------------------|---------------------------------------------------------------------------------------------------|----------|
| `user-service`         | контроллеры (MockMvc), сервис (Mockito), ссылки HATEOAS, продюсер Kafka                          | не нужен |
| `user-service`         | сквозные тесты API на PostgreSQL (Testcontainers)                                                 | **нужен** |
| `notification-service` | интеграционные тесты: Kafka (Testcontainers) и тестовый SMTP (GreenMail)                          | **нужен** |
| `api-gateway`          | fallback-контроллер шлюза                                                                         | не нужен |
| `discovery-server`, `config-server` | запуск контекста приложения                                                          | не нужен |

Тестам не нужны запущенные config-server и Eureka: в тестовых ресурсах сервисов они отключены. Тестовые БД и Kafka поднимаются в отдельных контейнерах и не затрагивают окружение из `docker-compose.yml`. При сборке образов тесты не запускаются.

Сквозная проверка всей системы в контейнерах: `scripts/smoke-test.sh`.

## Управление окружением

| Задача                                | Команда                                                          |
|---------------------------------------|------------------------------------------------------------------|
| логи сервиса                          | `docker compose logs -f user-service`                            |
| состояние и здоровье                  | `docker compose ps`                                              |
| пересобрать и перезапустить сервис    | `docker compose up -d --build user-service`                      |
| перезапустить без пересборки          | `docker compose restart user-service`                            |
| остановить один сервис                | `docker compose stop user-service`                               |
| список топиков Kafka                  | `docker compose exec kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:29092 --list` |
| консоль PostgreSQL                    | `docker compose exec postgres psql -U postgres -d user_service`  |
| полный сброс (данные будут удалены)   | `docker compose down -v`                                         |