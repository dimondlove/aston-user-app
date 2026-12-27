# discovery-server

Сервер обнаружения сервисов (Service Discovery) на Netflix Eureka. Микросервисы регистрируются в нём при старте, а `api-gateway` берёт из него адреса экземпляров сервисов, чтобы направлять запросы по именам (`lb://user-service`).

Описание всей системы и запуск в Docker Compose: [корневой README](../README.md).

## Стек

- Java 17
- Spring Boot 4.0.11 (Actuator)
- Spring Cloud 2025.1.6 (Netflix Eureka Server)

## Порт

**8761**. Дашборд: http://localhost:8761.

## Зачем нужен

```text
 user-service ---------+
 notification-service -+--- регистрация и heartbeat ---> discovery-server :8761
 api-gateway ----------+                                        |
        ^                                                       |
        +--------------- список экземпляров сервисов -----------+
```

- сервисы регистрируются под именем из `spring.application.name` (в дашборде имя пишется заглавными: `USER-SERVICE`);
- каждые несколько секунд сервис присылает heartbeat; при его отсутствии экземпляр удаляется из реестра;
- `api-gateway` запрашивает реестр и по маршруту `lb://user-service` выбирает доступный экземпляр.

## Запуск

### В составе всей системы (Docker Compose)

Из корня репозитория:

```bash
docker compose up -d --build
```

Контейнер `discovery-server` запускается одним из первых: от него зависят остальные Spring-модули (healthcheck на `/actuator/health`).

### Из IDE

Запусти `DiscoveryServerApplication` из IDE или из папки модуля:

```bash
mvn spring-boot:run
```

Это первый модуль в порядке запуска при работе из IDE: затем запускаются `config-server`, сервисы и шлюз. Для работы самого `discovery-server` другие модули не нужны.

## Конфигурация

Настройки лежат в самом модуле, `src/main/resources/application.yml` (Eureka-сервер не использует config-server):

```yaml
server:
  port: 8761

spring:
  application:
    name: discovery-server

eureka:
  client:
    # сам Eureka-сервер в Eureka не регистрируем (одиночный узел)
    register-with-eureka: false
    fetch-registry: false
  server:
    # только для разработки: быстро убирать упавшие экземпляры из реестра
    enable-self-preservation: false
    eviction-interval-timer-in-ms: 5000
    # не отдавать клиентам устаревший кэш реестра (только для разработки)
    use-read-only-response-cache: false
```

| Параметр                                   | Значение | Зачем                                                                  |
|--------------------------------------------|----------|------------------------------------------------------------------------|
| `register-with-eureka`, `fetch-registry`   | `false`  | единственный узел не регистрируется сам в себе                         |
| `enable-self-preservation`                 | `false`  | упавшие экземпляры удаляются из реестра, а не «замораживаются»         |
| `eviction-interval-timer-in-ms`            | `5000`   | проверка устаревших регистраций каждые 5 секунд                        |
| `use-read-only-response-cache`             | `false`  | клиенты сразу видят новые экземпляры (без задержки до 30 секунд)       |

Эти настройки подходят для разработки. Для боевого окружения self-preservation включают, кэш не отключают, а Eureka запускают в нескольких экземплярах.

Адрес, по которому клиенты регистрируются, задаётся на config-server (`configurations/application.yml` для запуска из IDE и `application-docker.yml` для Docker):

| Режим | `eureka.client.service-url.defaultZone`    |
|-------|--------------------------------------------|
| IDE   | `http://localhost:8761/eureka/`            |
| Docker| `http://discovery-server:8761/eureka/`     |

## Проверка

| Что                                   | Как                                                                          |
|---------------------------------------|------------------------------------------------------------------------------|
| дашборд                               | http://localhost:8761, в разделе Instances currently registered with Eureka перечислены сервисы |
| реестр в JSON                         | `curl -H "Accept: application/json" http://localhost:8761/eureka/apps`       |
| состояние самого сервера              | `curl http://localhost:8761/actuator/health`                                 |

После запуска всех модулей в реестре должны быть `API-GATEWAY`, `USER-SERVICE` и `NOTIFICATION-SERVICE`.

## Тесты

```bash
mvn test
```

В модуле стандартный тест запуска контекста приложения (`DiscoveryServerApplicationTests`), Docker не нужен.

## Структура проекта

```text
src/main/java/ru/rudnev/discoveryserver/
└── DiscoveryServerApplication.java      (@SpringBootApplication, @EnableEurekaServer)

src/main/resources/
└── application.yml
```