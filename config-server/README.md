# config-server

Сервер внешней конфигурации (External Configuration) на Spring Cloud Config. Хранит настройки всех сервисов в одном месте и отдаёт их по HTTP при старте приложений.

Описание всей системы и запуск в Docker Compose: [корневой README](../README.md).

## Стек

- Java 17
- Spring Boot 4.0.11 (Actuator)
- Spring Cloud 2025.1.6 (Config Server)

## Порт

**8888**.

## Как работает

```text
 user-service ---------+
 notification-service -+--- при старте запрашивают настройки ---> config-server :8888
 api-gateway ----------+                                                  |
                                                                          v
                                                  src/main/resources/configurations/
```

Каждый клиент в своём `application.properties` / `application.yml` указывает только имя приложения и адрес сервера:

```properties
spring.application.name=user-service
spring.config.import=configserver:${CONFIG_SERVER_URL:http://localhost:8888}
```

Сервер отдаёт настройки по имени приложения и профилю. Клиент без доступного config-server не запускается: это сознательное поведение.

## Запуск

### В составе всей системы (Docker Compose)

Из корня репозитория:

```bash
docker compose up -d --build
```

Контейнер `config-server` запускается до сервисов (healthcheck на `/actuator/health`). Конфигурации входят в образ: после изменения файлов его нужно пересобрать:

```bash
docker compose up -d --build config-server
```

и перезапустить сервисы, которым нужны новые настройки (`docker compose restart user-service`).

### Из IDE

Запусти `ConfigServerApplication` из IDE или из папки модуля:

```bash
mvn spring-boot:run
```

Запускается перед сервисами и шлюзом. Для работы самого `config-server` другие модули не нужны.

## Конфигурация сервера

`src/main/resources/application.yml`:

```yaml
server:
  port: 8888

spring:
  application:
    name: config-server
  profiles:
    active: native
  cloud:
    config:
      server:
        native:
          search-locations: classpath:/configurations
```

Профиль `native` означает, что настройки читаются из файлов, а не из Git. Папка называется `configurations`, а не `config`: Spring Boot сам читает `classpath:/config/`, и общий `application.yml` из неё стал бы применяться к самому config-server.

## Файлы настроек

Файлы лежат в `src/main/resources/configurations/`. Имя файла определяет, кому и в каком профиле он отдаётся.

| Файл                              | Кому отдаётся                            | Что внутри                                                    |
|-----------------------------------|------------------------------------------|---------------------------------------------------------------|
| `application.yml`                 | всем сервисам                            | регистрация в Eureka (адрес `localhost`)                      |
| `application-docker.yml`          | всем сервисам, профиль `docker`          | адрес Eureka `discovery-server`, ускоренное обновление реестра |
| `user-service.properties`         | `user-service`                           | порт, БД, JPA, Kafka producer, Swagger                        |
| `user-service-docker.properties`  | `user-service`, профиль `docker`         | БД `postgres:5432`, Kafka `kafka:29092`                       |
| `notification-service.yml`        | `notification-service`                   | порт, Kafka consumer, SMTP-сервер, Swagger                    |
| `notification-service-docker.yml` | `notification-service`, профиль `docker` | Kafka `kafka:29092`, SMTP `mailpit:1025`                      |
| `api-gateway.yml`                 | `api-gateway`                            | порт, маршруты, параметры circuit breaker                     |

### Профили

- **Без профиля** (запуск из IDE): применяются файлы без суффикса, адреса `localhost`.
- **Профиль `docker`** (контейнеры): `docker-compose.yml` запускает сервисы с `SPRING_PROFILES_ACTIVE=docker`, и к обычным настройкам добавляются файлы `*-docker.*`.

Порядок применения для сервиса `user-service` с профилем `docker`, от старшего к младшему:

1. `user-service-docker.properties`
2. `user-service.properties`
3. `application-docker.yml`
4. `application.yml`

Файл `*-docker.*` нужно создавать только для тех настроек, которые отличаются в контейнерной среде.

### Секреты

Логин и пароль почты в файлах не хранятся: `notification-service` берёт их из переменных окружения `MAIL_USERNAME` и `MAIL_PASSWORD`. Пароль БД лежит открытым текстом (допустимо для разработки).

## Проверка

Посмотреть, какие настройки получит сервис:

| Запрос                                                  | Что отдаёт                                  |
|---------------------------------------------------------|---------------------------------------------|
| http://localhost:8888/user-service/default              | настройки `user-service` без профиля        |
| http://localhost:8888/user-service/docker               | настройки `user-service` с профилем `docker`|
| http://localhost:8888/notification-service/docker       | настройки `notification-service`            |
| http://localhost:8888/api-gateway/default               | настройки `api-gateway`                     |
| http://localhost:8888/actuator/health                   | состояние самого сервера                    |

Ответ содержит список источников настроек (`propertySources`) с именами файлов и значениями.

## Тесты

```bash
mvn test
```

В модуле стандартный тест запуска контекста приложения (`ConfigServerApplicationTests`), Docker не нужен.

## Структура проекта

```text
src/main/java/ru/rudnev/configserver/
└── ConfigServerApplication.java      (@SpringBootApplication, @EnableConfigServer)

src/main/resources/
├── application.yml
└── configurations/
    ├── application.yml
    ├── application-docker.yml
    ├── user-service.properties
    ├── user-service-docker.properties
    ├── notification-service.yml
    ├── notification-service-docker.yml
    └── api-gateway.yml
```