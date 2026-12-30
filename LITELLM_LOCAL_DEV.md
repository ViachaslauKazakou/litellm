# LiteLLM для локальной разработки

Этот вариант запускает отдельный LiteLLM Proxy на `http://localhost:4000` и
подключается к общей Docker-сети `learn-service`. PostgreSQL берётся из уже
запущенного `learn-service` по адресу `postgres:5432`; второй контейнер
PostgreSQL и отдельная Docker-сеть не создаются. В существующем сервере
автоматически создаётся отдельная база `litellm_standalone_dev`; данные приложения
`learn-service` не используются.

Сервисы `learn-service`, подключённые к этой же сети, обращаются к proxy по
прежнему адресу `http://litellm:4000`. Контейнер сохраняет прежнее имя
`litellm_dev`; с хоста для ручной проверки используется `http://localhost:4000`.
Новый proxy загружает model aliases из локального `litellm-config.yaml`.

## Запуск

```sh
make litellm-dev-up
```

При первом запуске скрипт создаст `.env.litellm.dev` с локальными параметрами
общей сети (`learn-service_ai_network_dev`), PostgreSQL (сервис `postgres`,
пользователь `docker`) и случайными
`LITELLM_MASTER_KEY` / `LITELLM_SALT_KEY`. Секретный файл исключён из Git.
Откройте `http://localhost:4000/ui`; для входа используйте значение
`LITELLM_MASTER_KEY` из `.env.litellm.dev`. Для переноса provider keys из
запущенного старого proxy выполните `make litellm-dev-import-env`; секреты будут
скопированы в локальный env-файл без вывода значений. После этого перезапустите
новый proxy командой `make litellm-dev-up`. После последующих изменений
`litellm-config.yaml` применяйте конфиг командой `make litellm-dev-restart`.

Чтобы LearnService использовал standalone proxy под прежним адресом
`http://litellm:4000`, синхронизируйте master key и пересоздайте только app и
worker:

```sh
make litellm-dev-sync-app-key
```

Команда обновляет все дубли `LITELLM_MASTER_KEY` в `learn-service/.env`,
выставляет ему права `0600` и не запускает/не перезапускает Postgres или старый
LiteLLM.

Запуск сначала проверяет наличие общей сети, затем доступность PostgreSQL. Если
одна из проверок не проходит, LiteLLM не запускается и новый Postgres не
создаётся. Если имя сети learn-service отличается, укажите его в
`LEARN_SERVICE_NETWORK` в `.env.litellm.dev`. При необходимости также измените
`POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_USER` и `POSTGRES_PASSWORD`.
Пользователь PostgreSQL должен иметь право `CREATEDB`; пароль в `DATABASE_URL`
должен быть URL-безопасным.

## Проверка голосового API

Версия LTS: `v1.108.33`. Модель `gpt-live-1.2` требует
`OPENAI_API_KEY` в локальном env и пользовательский виртуальный ключ,
допускающий модель и `/v1/live/sessions`. Это отдельный WebSocket API,
не замена существующим STT/TTS.
Проверьте доступность через `/health/liveness` и каталог `/v1/models`.
Реальный диалог является платным: используйте короткую сессию с временным
ключом и ограниченным бюджетом, затем проверьте журнал расходов и удалите ключ.
При обновлении с предыдущей версии сначала сохраните резервную копию
`litellm_standalone_dev`, а после запуска проверьте число виртуальных ключей.
Локальный тест 22.12.2026: 19 ключей сохранены, ответ на русском получен,
временный ключ удалён, фактическое списание $0.0025.

## Nemotron: нативные инструменты и контекст 8k

В обеих конфигурациях `nemotron-3-nano:4b` сохраняет прежний публичный алиас
и `supports_function_calling: true`, но использует `ollama_chat/` (`/api/chat`).
В LiteLLM v1.108.33 адаптер `ollama/` при наличии `tools` эмулирует вызов
функций через `/api/generate` и принудительно включает JSON-режим. Это может
привести к ответу `{}` вместо обычного сообщения. `num_ctx: 8192` оставляет
запас для контекста форума, инструментов и ответа; большее окно повышает
потребление RAM, особенно при параллельной генерации. После отдельно
согласованного перезапуска LiteLLM проверьте доступность прежнего алиаса,
текстовый ответ с переданными `tools` и контекст в `ollama ps`.
Локальная проверка конфигов без обращения к моделям или VPS:
`ruby scripts/test_litellm_ollama_config.rb`.

## Управление

```sh
make litellm-dev-status
make litellm-dev-logs
make litellm-dev-down
```

Остановка LiteLLM не останавливает PostgreSQL и не удаляет базу `litellm`.
Для удаления созданной БД это нужно сделать отдельно в PostgreSQL.


## Realtime TTS (LearnService #604)

Alias `gpt-realtime-2.1-mini` routes to OpenAI using `/v1/realtime`,
not the deprecated `/v1/audio/speech`. Text $0.60/$2.40 per million
input/output tokens; audio $10/$20 per million, as documented on
[OpenAI model page](https://developers.openai.com/api/docs/models/gpt-realtime-2.1-mini)
on 30 December 2026. Preserve the existing GPT-Live alias.
Before LearnService deployment, explicitly allow the Realtime alias on
eligible restricted virtual keys. Do not silently widen model allowlists.
The previous tts-1 alias is temporarily retained for unchanged clients
until they migrate; OpenAI retirement is 6 January 2027.
