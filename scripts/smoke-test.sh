#!/usr/bin/env bash
# Проверка взаимодействия сервисов в контейнерной среде.
#
# Запуск из корня репозитория (после docker compose up -d --build):
#   bash scripts/smoke-test.sh                    # основные проверки
#   bash scripts/smoke-test.sh --circuit-breaker  # + остановка user-service и проверка fallback шлюза

set -u

GATEWAY_URL="${GATEWAY_URL:-http://localhost:8080}"
EUREKA_URL="${EUREKA_URL:-http://localhost:8761}"
CONFIG_URL="${CONFIG_URL:-http://localhost:8888}"
MAILPIT_URL="${MAILPIT_URL:-http://localhost:8025}"

WITH_CIRCUIT_BREAKER=0
WITH_KAFKA_RESILIENCE=0
for arg in "$@"; do
  case "$arg" in
    --circuit-breaker)  WITH_CIRCUIT_BREAKER=1 ;;
    --kafka-resilience) WITH_KAFKA_RESILIENCE=1 ;;
    --all)              WITH_CIRCUIT_BREAKER=1; WITH_KAFKA_RESILIENCE=1 ;;
    *) echo "Неизвестный параметр: $arg"; exit 2 ;;
  esac
done

FAILED=0
BODY="$(mktemp)"
trap 'rm -f "$BODY"' EXIT

step() { echo; echo "== $1"; }
ok()   { echo "  [ OK ] $1"; }
bad()  { echo "  [FAIL] $1"; FAILED=1; }

# wait_for "описание" таймаут_сек функция  (ждёт, пока функция вернёт 0)
wait_for() {
  local description="$1" timeout="$2" check="$3" waited=0
  until "$check"; do
    if [ "$waited" -ge "$timeout" ]; then bad "$description (не дождались за ${timeout}с)"; return 1; fi
    sleep 3; waited=$((waited + 3))
  done
  ok "$description"
}

# http МЕТОД URL [JSON]: печатает код ответа, тело сохраняет в $BODY
http() {
  local method="$1" url="$2" data="${3:-}"
  if [ -n "$data" ]; then
    curl -s -o "$BODY" -w '%{http_code}' -X "$method" -H 'Content-Type: application/json' -d "$data" "$url"
  else
    curl -s -o "$BODY" -w '%{http_code}' -X "$method" "$url"
  fi
}

# expect_code "описание" ожидаемый_код МЕТОД URL [JSON]
expect_code() {
  local description="$1" expected="$2" code
  shift 2
  code="$(http "$@")"
  if [ "$code" = "$expected" ]; then ok "$description (HTTP $code)"; else bad "$description: ожидали HTTP $expected, получили $code"; fi
}

body_contains() { grep -q -- "$1" "$BODY"; }

mails_for() {  # сколько писем в Mailpit адресовано $1
  curl -s "$MAILPIT_URL/api/v1/messages?limit=500" | grep -o -- "$1" | wc -l | tr -d ' '
}

# ---------------------------------------------------------------------------
step "1. Система запущена"
gateway_up()  { curl -fs "$GATEWAY_URL/actuator/health" > /dev/null; }
wait_for "api-gateway отвечает на /actuator/health" 240 gateway_up || { echo "Система не запущена, дальше проверять нечего."; exit 1; }

# ---------------------------------------------------------------------------
step "2. Service Discovery: сервисы зарегистрированы в Eureka"
eureka_has() { curl -s -H 'Accept: application/json' "$EUREKA_URL/eureka/apps" | grep -q "\"name\":\"$1\""; }
for app in API-GATEWAY USER-SERVICE NOTIFICATION-SERVICE; do
  check() { eureka_has "$app"; }
  wait_for "$app зарегистрирован в Eureka" 60 check
done

# ---------------------------------------------------------------------------
step "3. External Configuration: config-server отдаёт настройки профиля docker"
code="$(http GET "$CONFIG_URL/user-service/docker")"
if [ "$code" = "200" ] && body_contains 'jdbc:postgresql://postgres:5432'; then
  ok "user-service получает БД postgres:5432 (HTTP 200)"
else bad "user-service/docker: HTTP $code, адрес БД из контейнерного профиля не найден"; fi
code="$(http GET "$CONFIG_URL/notification-service/docker")"
if [ "$code" = "200" ] && body_contains 'mailpit'; then
  ok "notification-service получает SMTP mailpit (HTTP 200)"
else bad "notification-service/docker: HTTP $code, SMTP из контейнерного профиля не найден"; fi

# ---------------------------------------------------------------------------
step "4. API Gateway: маршрутизация на user-service через Eureka (lb://)"
root_ok()  { [ "$(http GET "$GATEWAY_URL/api")" = "200" ] && body_contains '_links'; }
users_ok() { [ "$(http GET "$GATEWAY_URL/api/users")" = "200" ]; }
wait_for "GET /api доходит до user-service, в ответе HATEOAS-ссылки" 90 root_ok
wait_for "GET /api/users возвращает 200" 30 users_ok

# ---------------------------------------------------------------------------
step "5. user-service: создание пользователя, PostgreSQL"
EMAIL="smoke-$(date +%s)@example.com"
code="$(http POST "$GATEWAY_URL/api/users" "{\"name\":\"Smoke Test\",\"email\":\"$EMAIL\",\"age\":30}")"
if [ "$code" = "201" ]; then
  ok "POST /api/users (HTTP 201)"
  USER_ID="$(grep -o '"id":[0-9]*' "$BODY" | head -1 | cut -d: -f2)"
  [ -n "$USER_ID" ] && ok "пользователь сохранён в БД, id=$USER_ID" || bad "в ответе нет id"
  if body_contains "$GATEWAY_URL/api/users/$USER_ID"; then
    ok "ссылки HATEOAS указывают на адрес шлюза"
  else bad "ссылки HATEOAS не содержат $GATEWAY_URL (проверь server.forward-headers-strategy)"; fi
else
  bad "POST /api/users: ожидали HTTP 201, получили $code"; USER_ID=""
fi
expect_code "повторное создание с тем же email отклоняется" 409 POST "$GATEWAY_URL/api/users" "{\"name\":\"Dup\",\"email\":\"$EMAIL\",\"age\":30}"
expect_code "невалидные данные отклоняются" 400 POST "$GATEWAY_URL/api/users" '{"name":"","email":"bad","age":500}'
[ -n "$USER_ID" ] && expect_code "GET /api/users/$USER_ID" 200 GET "$GATEWAY_URL/api/users/$USER_ID"

# ---------------------------------------------------------------------------
step "6. Kafka -> notification-service -> SMTP: письмо о создании"
mail_1() { [ "$(mails_for "$EMAIL")" -ge 1 ]; }
wait_for "в Mailpit появилось письмо для $EMAIL" 60 mail_1

# ---------------------------------------------------------------------------
step "7. Удаление пользователя и письмо об удалении"
if [ -n "$USER_ID" ]; then
  expect_code "DELETE /api/users/$USER_ID" 204 DELETE "$GATEWAY_URL/api/users/$USER_ID"
  expect_code "после удаления пользователь не находится" 404 GET "$GATEWAY_URL/api/users/$USER_ID"
  mail_2() { [ "$(mails_for "$EMAIL")" -ge 2 ]; }
  wait_for "в Mailpit появилось второе письмо (об удалении)" 60 mail_2
fi

# ---------------------------------------------------------------------------
step "8. notification-service: REST API через шлюз"
expect_code "POST /api/notifications/send" 200 POST "$GATEWAY_URL/api/notifications/send" "{\"email\":\"$EMAIL\",\"operation\":\"CREATED\"}"
mail_3() { [ "$(mails_for "$EMAIL")" -ge 3 ]; }
wait_for "в Mailpit появилось третье письмо (отправлено через REST)" 30 mail_3

# ---------------------------------------------------------------------------
if [ "$WITH_CIRCUIT_BREAKER" = "1" ]; then
  step "9. Circuit Breaker: user-service остановлен"
  docker compose stop user-service > /dev/null 2>&1 && ok "user-service остановлен" || bad "не удалось остановить user-service"

  not_503=0
  for i in 1 2 3 4 5 6; do
    code="$(http GET "$GATEWAY_URL/api/users")"
    [ "$code" = "503" ] || { not_503=1; echo "         запрос $i: HTTP $code"; }
  done
  [ "$not_503" = "0" ] && ok "шлюз отвечает 503 на все 6 запросов (fallback / цепь разомкнута)" || bad "часть ответов не 503"
  body_contains 'user-service' && ok "в теле fallback-ответа указан user-service" || bad "в теле fallback нет имени сервиса"

  step "10. Восстановление после запуска user-service"
  docker compose start user-service > /dev/null 2>&1 && ok "user-service запущен" || bad "не удалось запустить user-service"
  recovered() { [ "$(http GET "$GATEWAY_URL/api/users")" = "200" ]; }
  wait_for "шлюз снова отдаёт 200 (цепь замкнулась)" 240 recovered
fi

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
if [ "$WITH_KAFKA_RESILIENCE" = "1" ]; then
  step "11. Kafka хранит события, пока notification-service остановлен"
  docker compose stop notification-service > /dev/null 2>&1 && ok "notification-service остановлен" || bad "не удалось остановить notification-service"

  OFFLINE_EMAIL="smoke-offline-$(date +%s)@example.com"
  code="$(http POST "$GATEWAY_URL/api/users" "{\"name\":\"Offline Test\",\"email\":\"$OFFLINE_EMAIL\",\"age\":30}")"
  if [ "$code" = "201" ]; then
    ok "user-service создал пользователя, хотя notification-service недоступен (HTTP 201)"
    OFFLINE_ID="$(grep -o '"id":[0-9]*' "$BODY" | head -1 | cut -d: -f2)"
  else
    bad "создание пользователя при остановленном notification-service: HTTP $code"; OFFLINE_ID=""
  fi

  sleep 5
  if [ "$(mails_for "$OFFLINE_EMAIL")" = "0" ]; then ok "пока сервис остановлен, письмо не отправлено"; else bad "письмо пришло при остановленном сервисе"; fi

  docker compose start notification-service > /dev/null 2>&1 && ok "notification-service запущен" || bad "не удалось запустить notification-service"
  offline_mail() { [ "$(mails_for "$OFFLINE_EMAIL")" -ge 1 ]; }
  wait_for "после запуска сервис дочитал событие из Kafka и отправил письмо" 240 offline_mail

  [ -n "$OFFLINE_ID" ] && http DELETE "$GATEWAY_URL/api/users/$OFFLINE_ID" > /dev/null
fi
echo
if [ "$FAILED" = "0" ]; then echo "ИТОГ: все проверки пройдены"; else echo "ИТОГ: есть непройденные проверки"; fi
exit "$FAILED"