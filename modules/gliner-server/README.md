# GLiNER2.5 Multi на хомлабе

Модуль `lattice.gliner-server` запускает энкодер на Intel GPU через OpenVINO и
использует нативные головы Fastino на CPU. [Nix-пакет](./../../packages/gliner-server/package.nix)
закрепляет веса, экспорт энкодера и зависимости Python. Сервис читает их из Nix store
и слушает loopback. [Конфигурация хомлаба](./../../nodes/mytecor-homelab/config.nix)
выводит логическое имя `gliner` через существующий llm-gateway.

Клиент вызывает `POST /v1/chat/completions` с обычным ключом gateway. Передайте
одно текстовое сообщение `user` и нативную [схему Fastino](https://github.com/fastino-ai/GLiNER2/blob/v2.2.0/gliner2/inference/schema.py).

```json
{
  "model": "gliner",
  "messages": [{"role": "user", "content": "Анна Петрова приехала в Ханой."}],
  "schema": {"entities": ["person", "location"]},
  "include_spans": true,
  "include_confidence": true
}
```

Результат сериализован как JSON-строка в `choices[0].message.content`.
`threshold` по умолчанию равен 0.5. Лимиты — 64 КиБ на тело и 512 входных токенов
вместе со схемой. Один запрос выполняется одновременно. Сервис принимает
синхронные Chat Completions с нативной схемой.

Журнал сервиса показывает готовность GPU и время обработки запросов.
Проверка готовности напрямую с ноды — `http://127.0.0.1:9230/health`.

```sh
systemctl status gliner-server
journalctl -u gliner-server -n 50
```
