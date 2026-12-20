# Архитектура Lattice

## Архитектура сети

Сеть строится как набор равноправных нод. Каждая нода может:

- устанавливать связь с другими узлами через Reticulum
- принимать административные подключения через rnsh
- выступать как постоянный или временный участник сети

## Точки входа Reticulum

На старте узлы подключаются исходящими TCP-соединениями к двум публичным transport-узлам:
`sydney.reticulum.au:4242` и `node.reticulumnet.nl:4242`. Собственный публичный сервер не требуется.
Клиенты за NAT не открывают входящие TCP-порты. Публичные узлы маршрутизируют трафик; право
выполнять команды определяется отдельно allowlist слушателя rnsh.

Общий реестр [`profiles/networking/reticulum.nix`](./profiles/networking/reticulum.nix)
распространяется через flake/`comin`. Профиль [`rns-network`](./profiles/rns-network/README.md)
генерирует TCPClientInterface для каждого peer. AutoInterface, входящий listener, transport routing
и HTTP control plane по умолчанию выключены. Ноды получают одинаковый набор peers без ручной
настройки адреса на каждой машине. Реестр можно заменить типизированной опцией `uplinks`.

Два gateway уменьшают зависимость от единственного endpoint, но общая внешняя инфраструктура
остаётся добровольной и может иметь общие маршруты. Список — начальный bootstrap; автоматическое
обнаружение и подключение peers рассматривается после проверки поддержки в закреплённом `rns-rs`.
Механизм публичного подключения описан в
[руководстве Reticulum](https://reticulum.network/manual/gettingstartedfast.html#connect-to-the-distributed-backbone).

На homelab transport routing включён для обслуживания локального rnsh через публичные peers.
Транспорт работает как `rns`, remote shell — как отдельный пользователь `rnsh`
без sudo/root-привилегий. Identity оператора хранится на Mac отдельно от SSH/age; на ноде
разрешён её публичный hash. `/var/lib/rns` и `/var/lib/rnsh` сохраняются в `/persist`.
`--config` rnsh указывает на его собственный каталог, `--rnsconfig` — на каталог Reticulum.

## Wi-Fi-радио ноды: результат живого теста STA+AP

Физическое Wi-Fi-радио на ноде (Realtek RTL8822CE, драйвер `rtw88_8822ce`) имеет **один
радио-канал** и допускает ровно один client-линк при ровно одном AP-интерфейсе:

```text
valid interface combinations:
       * #{ managed } <= 1, #{ AP } <= 1,
         total <= 2, #channels <= 1
```

Живым тестом на ноде (зафиксирован в снятом модуле `wireless-hotspot`, реализация
**одновременного** STA+AP) установлено:

- Одновременный STA+AP **работает только при STA на 2.4 GHz**.
- Как только STA уходит на **5 GHz**, concurrent AP ломается во всех проверенных режимах
  (VHT20 рвёт data path, VHT80 валит hostapd, HT20 — клиент не ассоциируется).
- Причина — единый радио-чип (`#channels <= 1`): STA и AP обязаны делить один канал.
  Рабочий вариант с одновременностью требует **отдельного второго Wi-Fi-радио**.

Поэтому одновременный STA+AP на этом железе осознанно не используется. Поддерживаемый способ
дать ноде роль точки доступа — **переключение режима целиком** (проводной аплинк есть → Wi-Fi
работает только как AP, STA выключен; провода нет → Wi-Fi возвращается в клиентский режим),
см. [F17](./roadmap/f17-wifi-hotspot-switch/README.md).
Ограничения VHT выше относятся к concurrent STA+AP. В переключаемом AP-only состоянии STA
полностью отключён, поэтому точка доступа может использовать отдельный 5 GHz VHT80-конфиг.

## Нода

Базовая нода состоит из следующих компонентов:

- **NixOS** - операционная система узла. Используется для декларативной и воспроизводимой настройки системы
- **Reticulum** - сетевой стек для связи между узлами. Обеспечивает адресацию и маршрутизацию внутри сети Lattice
- **rnsh** - доступ по ssh поверх Reticulum. Используется для администрирования нод без прямой IP-доступности

## Структура ноды по слоям

Конфигурация каждой ноды собирается из слоев. Каждый слой отвечает только за свою часть системы и не должен дублировать ответственность других слоев.

- [hardware/](./hardware/README.md) - описывает платформу ноды: диски, загрузчик, файловые системы, драйверы, сетевые интерфейсы и параметры устройства
- [packages/](./packages/README.md) - добавляет локальные пакеты и оверлеи, если нужного пакета нет в общем репозитории Nix
- [modules/](./modules/README.md) - предоставляет переиспользуемые NixOS-модули без инфраструктурных дефолтов
- [profiles/](./profiles/README.md) - собирает повторяемые роли, сервисы и инфраструктурные дефолты сети
- [nodes/](./nodes/README.md) - связывает выбранное железо, профили, модули, секреты и файлы в итоговую конфигурацию конкретного узла

## Схема связей сервисов

Диаграммы ниже визуализируют взаимодействие компонентов и сервисов Lattice без привязки
к конкретным сетевым портам.

При любых архитектурных изменениях (добавление, удаление сервиса или смена связей)
агенты обязаны обновлять эти диаграммы в соответствии с инструкциями в [AGENTS.md](./AGENTS.md).

### Общая карта сервисов

Общая карта и baseline флоу ниже отражают существующие роли сервисов. Будущее изменение границ
`taskd`/`agentd`, Git review и отдельная координация показаны в
[целевой схеме](#целевая-схема-автономной-работы); они пока не реализованы.

```mermaid
flowchart TD
    subgraph Clients["Клиентский доступ"]
        Client["Клиент / Оператор<br/>(Браузер, CLI, rnsh)"]
    end

    subgraph Ingress["Ингресс и безопасность"]
        Caddy["Caddy<br/>(Единый reverse proxy)"]
        Authentik["Authentik<br/>(SSO, OIDC и ForwardAuth)"]
        Avahi["Avahi<br/>(mDNS анонсы)"]
        Yggdrasil["Yggdrasil<br/>(IPv6 mesh-сеть)"]
    end

    subgraph Agents["Задачи и агенты"]
        GitWatchd["git-watchd<br/>(Отслеживание ревизий Git)"]
        Taskd["taskd<br/>(Реквайлер задач)"]
        Agentd["agentd<br/>(Исполнитель задач)"]
        R1s["r1s / r1sd<br/>(OCI контейнеры)"]
        HydraACP["hydra-acp<br/>(ACP daemon агента Pi)"]
        AcpWeb["acp-web<br/>(Web UI клиента ACP)"]
    end

    subgraph Browser["Браузерный стек"]
        BrowserIngress["browser-ingress<br/>(DevTools, CDP proxy и проверка API-ключей)"]
        Moli["Moli<br/>(Браузер удалённой отладки)"]
        Foxbridge["Foxbridge<br/>(CDP-прокси)"]
        Camoufox["Camoufox<br/>(Браузер агента)"]
    end

    subgraph Messaging["Telegram, сбор данных и хранилище"]
        TelegramGateway["telegram-gateway<br/>(HTTP API истории и журнала)"]
        Knowledge["knowledge<br/>(Извлечение, хранение и поиск знаний)"]
        DepotAPI["depot-api<br/>(Локальный Media CAS и HTTP-приём объявлений)"]
        DepotWorkers["depot-workers<br/>(Обработка, санитизация и синк в knowledge)"]
        DepotScrapers["depot-scrapers<br/>(Скраперы источников объявлений)"]
        Parser["parser<br/>(HTML AST парсер-сервис)"]
        NATS["NATS JetStream<br/>(Очереди пайплайна объявлений)"]
        PostgreSQL["PostgreSQL<br/>(Общая БД: Authentik, telegram-gateway, knowledge, depot, apartments)"]
        Telegram["Telegram<br/>(MTProto API)"]
    end

    subgraph AI["Инференс LLM"]
        ApartmentsAPI["apartments-api<br/>(Интерактивный поиск)"]
        ApartmentsWorker["apartments-worker<br/>(Фоновая обработка каталога)"]
        LLMGateway["llm-gateway<br/>(Маршрутизация и Strict JSON Schema)"]
        EmbeddingsDriver["embeddings-driver<br/>(Типизированный embeddings-адаптер)"]
        CpuMax["CPU-Max<br/>(EmbeddingGemma 2 на Intel N100)"]
        AdmytLlama["llama-server на admyt<br/>(EmbeddingGemma 2 на AMD EPYC)"]
        LlamaEmbeddings["llama-server<br/>(EmbeddingGemma 2 на Mac)"]
        Gliner["gliner-server<br/>(Извлечение информации)"]
        HTTPDriver["http-driver<br/>(Bifrost HTTP-адаптер)"]
        JEVDriver["jev-driver<br/>(Нативные типизированные решения)"]
        Agentrun["agentrun-openai<br/>(OpenAI-совместимый шлюз)"]
        MuseACP["muse-acp<br/>(Адаптер ACP / MSP)"]
        Muse["Muse Code<br/>(Агент с клиентскими MCP-инструментами)"]
        Meta["Meta AI<br/>(Провайдер Muse)"]
        Upstream["Внешние LLM провайдеры<br/>(Vertex AI, Gonka, Hyperfusion)"]
        JevGonka["Gonka Proxy<br/>(Текстовые решения JEV)"]
        TypeSafe["TypeSafe API<br/>(Решения, изображения и Box)"]
    end

    subgraph Observability["Наблюдаемость"]
        NodeStatus["node-status<br/>(Метрики хоста и systemd)"]
        Prometheus["Prometheus<br/>(Метрики)"]
        Alloy["Grafana Alloy<br/>(Сбор логов journald)"]
        Loki["Loki<br/>(Хранилище логов)"]
        Grafana["Grafana<br/>(Дашборды)"]
    end

    subgraph GitOps["GitOps и кэш"]
        Radicle["Radicle<br/>(P2P Git хранилище)"]
        CominSync["comin-source-sync<br/>(Нормализатор Git)"]
        Comin["comin<br/>(GitOps развёртывание)"]
        GitCache["git-cache-proxy<br/>(Кэш Git clone/fetch)"]
        Verdaccio["Verdaccio<br/>(Кэш npm пакетов)"]
    end

    subgraph Transport["Транспорт и шина"]
        RNS["Reticulum RNS<br/>(Сетевой стек)"]
        Rnsh["rnsh<br/>(Удалённый шелл)"]
        MeshBus["MeshBus<br/>(Pub/Sub шина сообщений)"]
    end

    Client --> Caddy
    Client --> Rnsh
    Avahi -.-> Client
    Yggdrasil --> Caddy

    Caddy --> Grafana
    Caddy --> Authentik
    Authentik --> PostgreSQL
    Caddy --> HydraACP
    Caddy --> AcpWeb
    Caddy <--> BrowserIngress
    Caddy --> TelegramGateway
    Caddy --> Knowledge
    TelegramGateway --> PostgreSQL
    Knowledge --> PostgreSQL
    Knowledge --> DepotAPI
    DepotAPI --> PostgreSQL
    DepotAPI --> NATS
    DepotWorkers --> PostgreSQL
    DepotWorkers --> NATS
    DepotWorkers -->|Ревизии и уникальные изображения| Knowledge
    DepotWorkers --> DepotAPI
    DepotWorkers --> LLMGateway
    DepotScrapers --> DepotAPI
    DepotScrapers --> NATS
    DepotScrapers --> Parser
    DepotScrapers --> TelegramGateway
    DepotScrapers --> BrowserIngress
    ApartmentsWorker --> PostgreSQL
    ApartmentsWorker --> NATS
    ApartmentsWorker --> Knowledge
    ApartmentsWorker -->|Чтение готовых векторов фото| DepotAPI
    TelegramGateway <-->|MTProto| Telegram
    BrowserIngress <--> Moli
    BrowserIngress <--> Foxbridge
    Foxbridge <-->|Juggler: ввод и screencast| Camoufox
    Caddy --> NodeStatus
    Caddy --> LLMGateway
    Caddy --> GitCache
    Caddy --> Verdaccio
    Caddy --> Radicle

    Caddy -.-> Authentik
    Grafana -.-> Authentik

    Prometheus --> LLMGateway
    Prometheus --> Knowledge
    Alloy -.-> CpuMax
    Prometheus --> NodeStatus
    Alloy --> Loki
    Alloy -.-> LLMGateway
    Alloy -.-> Caddy
    Grafana --> Prometheus
    Grafana --> Loki

    ApartmentsAPI --> LLMGateway
    ApartmentsWorker --> LLMGateway
    Knowledge --> LLMGateway
    HydraACP --> LLMGateway
    Agentrun --> MuseACP
    MuseACP --> Muse
    Muse --> Meta
    Agentrun --> LLMGateway
    LLMGateway -->|NDJSON| JEVDriver
    JEVDriver --> JevGonka
    JEVDriver --> TypeSafe
    LLMGateway -->|NDJSON embeddings| EmbeddingsDriver
    EmbeddingsDriver -->|OpenAI-совместимый HTTP| CpuMax
    EmbeddingsDriver -->|HTTP через Yggdrasil| AdmytLlama
    EmbeddingsDriver -->|OpenAI-совместимый HTTP через SSH-туннель| LlamaEmbeddings
    LLMGateway -->|NDJSON| HTTPDriver
    HTTPDriver --> Gliner
    HTTPDriver --> Upstream

    GitWatchd --> MeshBus
    MeshBus --> Taskd
    Taskd --> MeshBus
    MeshBus --> Agentd
    Agentd -->|Public run API| R1s
    Agentd -->|ACP over r1s tunnel| HydraACP
    Agentd --> Taskd
    Taskd --> Radicle

    MeshBus --> RNS
    Rnsh --> RNS

    Radicle --> CominSync
    CominSync --> Comin
    Comin --> Caddy
```

### Флоу 1: Ингресс, доступ и безопасность

Маршрутизация внешнего и локального трафика, завершение TLS, проверка авторизации
через Authentik ForwardAuth и OIDC или по API-ключу для CDP.

```mermaid
flowchart TD
    Client["Клиент / Оператор"]
    Avahi["Avahi<br/>(mDNS discovery)"]
    Yggdrasil["Yggdrasil<br/>(IPv6 mesh)"]
    Caddy["Caddy<br/>(Reverse proxy ingress)"]
    Authentik["Authentik<br/>(SSO & Auth)"]

    subgraph Backends["Локальные сервисы"]
        AcpUI["acp-web<br/>(Веб-интерфейс ACP)"]
        BrowserIngress["browser-ingress<br/>(DevTools, CDP proxy и проверка API-ключей)"]
        MoliBrowser["Moli<br/>(Браузер удалённой отладки)"]
        FoxBrowser["Foxbridge / Camoufox<br/>(Тест Firefox CDP)"]
        GrafanaSvc["Grafana<br/>(Дашборды)"]
        NodeStatusSvc["node-status<br/>(API статуса ноды)"]
        LLMGatewaySvc["llm-gateway<br/>(API инференса)"]
        HydraACPSvc["hydra-acp<br/>(WebSocket ACP)"]
        TelegramGateway["telegram-gateway<br/>(HTTP API с ключом клиента)"]
        KnowledgeSvc["knowledge<br/>(HTTP API знаний с ключом клиента)"]
        OtherServices["Кэш и GitOps<br/>(Radicle, git-cache, Verdaccio)"]
    end

    Avahi -. "Анонсирует *.local" .-> Client
    Client -- "LAN (*.local)" --> Caddy
    Client -- "Mesh (*.homelab.myt.su)" --> Yggdrasil
    Yggdrasil --> Caddy

    Caddy -- "ForwardAuth проверка" --> Authentik
    Authentik -. "Разрешение доступа" .-> Caddy

    Caddy --> AcpUI
    Caddy <--> BrowserIngress
    BrowserIngress <--> MoliBrowser
    BrowserIngress <--> FoxBrowser
    Caddy --> GrafanaSvc
    Caddy --> NodeStatusSvc
    Caddy --> LLMGatewaySvc
    Caddy --> HydraACPSvc
    Caddy --> TelegramGateway
    Caddy --> KnowledgeSvc
    Caddy --> OtherServices

    GrafanaSvc -- "OIDC OAuth аутентификация" --> Authentik
```

### Флоу 2: Постановка и выполнение задач (Task Pipeline & Agent Loop)

Single-agent baseline по [TASK_EXECUTION.md](./TASK_EXECUTION.md):
Git хранит `task.md` и результаты, `git-watchd` транслирует изменения в `MeshBus`,
`taskd` выполняет сверку и постановку, а `agentd` запускает контейнер в `r1s` и
управляет циклом исполнения через ACP. Реализация f19-02 использует public library API r1s:
на каждую задачу создаётся ephemeral client с logical run и tunnel. При переназначении execution
старый stream закрывается, создаётся новая ACP session с исходным task context. Полное
восстановление Git/verifier context и удалённая верификация остаются в f19-03;
режим `r1s` пока возвращает явную ошибку верификации после turn, не запускает checks на хосте
и не объявляет задачу выполненной. Режим `dummy` сохранён для deterministic pipeline.

```mermaid
flowchart TD
    User["Планировщик / Разработчик"]
    GitRepo["Git / Radicle<br/>(Хранилище task.md и TaskResult)"]
    GitWatchd["git-watchd<br/>(Адаптер изменений ревизий Git)"]
    MeshBus["MeshBus<br/>(Шина сообщений поверх Reticulum)"]
    Taskd["taskd<br/>(Реквайлер задач)"]
    Agentd["agentd<br/>(Исполнитель агента)"]
    R1s["r1s / r1sd<br/>(OCI рантайм контейнеров)"]
    Container["Агентский контейнер<br/>(Изолированное окружение)"]
    HydraACP["hydra-acp<br/>(ACP протокол взаимодействия)"]

    User -- "Создаёт или обновляет task.md" --> GitRepo
    GitWatchd -- "Опрашивает изменения ревизий" --> GitRepo
    GitWatchd -- "Событие изменения ревизии" --> MeshBus
    MeshBus -- "Уведомление о коммите" --> Taskd

    Taskd -- "Запрашивает актуальный TaskSpec" --> GitRepo
    Taskd -- "Отправляет TaskSpec на выполнение" --> MeshBus
    MeshBus --> Agentd

    Agentd -- "Public API: logical run" --> R1s
    R1s --> Container
    Agentd -- "ACP WebSocket через r1s tunnel" --> HydraACP
    HydraACP <--> Container

    Agentd -- "Возвращает TaskResult" --> Taskd
    Taskd -- "Фиксирует terminal result в Git" --> GitRepo
```

#### Целевая схема автономной работы

Направление F20–F23 согласовано 2026-11-02 и полностью описано в
[AGENT_WORKFLOW.md](./roadmap/AGENT_WORKFLOW.md). Это будущие границы, не текущий deployment:
`taskd` становится локальным CLI в контейнере, а `agentd` сверяет Git-задачи и запускает готовых
исполнителей. Каждый агент публикует рабочую ветку, отдельный Git review/trunk backend принимает
проверенный кандидат. Уточнение 2026-11-03: первым испытывается Gerrit; собственный `merged`
над bare Git рассматривается при несоответствии требованиям или чрезмерной сложности адаптации.
Backend до ADR не выбран. Ни Git-ядро принятия, ни r1s не знают устройства фич и задач.

```mermaid
flowchart TD
    Human["Человек<br/>(Требования и явный старт)"]
    Root["Root-агент<br/>(Обсуждение и драфт)"]
    Git["Git-репозиторий<br/>(Фичи, задачи, память и trunk)"]
    Watch["git-watchd<br/>(Изменения Git-ревизий)"]
    Bus["meshbus / RNS<br/>(Аутентифицированная связь)"]
    Agentd["agentd на нодах<br/>(Готовые задачи и сессии)"]
    Coord["Слой координации<br/>(Кворум физических нод)"]
    Runtime["r1s / r1sd<br/>(Контейнеры и runtime lease)"]
    subgraph Container["Контейнер исполнителя"]
        Agent["Агент<br/>(Planner, исполнитель, docs или reviewer)"]
        TaskCLI["taskd CLI<br/>(Формат и изменение задач)"]
        Worktree["Локальный Git<br/>(Рабочая ветка задачи)"]
    end
    Policy["Интеграция Lattice на нодах<br/>(Назначения, review и правила задач)"]
    Trunk["Git review / trunk на нодах<br/>(Единый принятый main)"]
    Checks["Независимые проверки<br/>(Результат для кандидата)"]
    Replication["Репликация Git<br/>(Radicle или замена)"]

    Human --> Root
    Root --> Policy
    Root --> Trunk
    Watch --> Git
    Watch --> Bus
    Bus --> Agentd
    Agentd --> Git
    Agentd <--> Coord
    Coord <--> Bus
    Agentd --> Runtime
    Runtime --> Container
    Agentd --> Agent
    Agent --> TaskCLI
    TaskCLI --> Worktree
    Agent --> Worktree
    Git --> Worktree
    Worktree --> Trunk
    Agent --> Policy
    Policy --> Trunk
    Policy <--> Coord
    Trunk <--> Coord
    Checks --> Policy
    Runtime --> Checks
    Trunk --> Git
    Git <--> Replication
```

Связь слоя координации идёт через существующий RNS; в общем realm голосуют только разрешённые
identity физических нод. Потеряв право сопровождения, `agentd` прекращает продление r1s run,
а работоспособный `r1sd` останавливает контейнер штатным lease. Реестр ACP-сессий не переносится
в файлы задач. Review/checks идут через интерфейс Lattice: доверенный сервис ноды проверяет
согласованное назначение и записывает решение в backend; долговременные credentials Gerrit
остаются на хостах. Сервисы на всех физических нодах используют общий слой F23 для перехода
ожидаемый SHA → точный итоговый SHA единого принятого `main`. Без большинства принятия ждут;
отстающая копия не принимает другую вершину. Radicle реплицирует Git, не определяя порядок принятия.
Конкретный протокол и recovery после частичного обновления ещё проверяются совместно в
[F22](./roadmap/f22-git-trunk-review/README.md) и
[F23](./roadmap/f23-distributed-coordination/README.md); схема описывает требования, а не готовую
атомарность Git-реплик. Между агентами нет обязательного A2A/ACP-канала.

### Флоу 3: Инференс LLM (AI Inference Flow)

Обработка запросов к моделям: логические классы (`stupid`, `standard`, `smart`),
маршрутизация, спекулятивный parallel race, взвешенная балансировка с учётом health
и fallback при сбоях апстримов.

```mermaid
flowchart TD
    subgraph Consumers["Потребители моделей"]
        HydraACP["hydra-acp<br/>(ACP агент Pi)"]
        Agentrun["agentrun-openai<br/>(OpenAI-совместимый шлюз)"]
        MuseACP["muse-acp<br/>(Адаптер ACP / MSP)"]
        Muse["Muse Code<br/>(Агент с клиентскими MCP-инструментами)"]
        Meta["Meta AI<br/>(Провайдер Muse)"]
        Jev["jev-ultrafast<br/>(Браузерный агент)"]
        DirectClient["Внешние клиенты<br/>(С клиентскими ключами)"]
        ApartmentsAPI["apartments-api<br/>(Интерактивный поиск)"]
        ApartmentsWorker["apartments-worker<br/>(Фоновый анализ каталога)"]
        Knowledge["knowledge<br/>(Извлечение, векторы фактов и семантический поиск)"]
        DepotWorkers["depot-workers<br/>(Отбор фотографий и кадров видео)"]
    end

    subgraph Gateway["LLM Gateway"]
        Router["Маршрутизатор моделей<br/>(stupid, standard, smart, jev)"]
        Balancer["Балансировщик и Health State<br/>(Учёт ошибок и латентности)"]
        Engine["Движок исполнения<br/>(Speculative race, retry, fallback)"]
        Structured["Structured Outputs<br/>(Валидация и исправление JSON)"]
        EmbeddingsDriver["embeddings-driver<br/>(Типизированный embeddings-адаптер)"]
        HTTPDriver["http-driver<br/>(Bifrost HTTP-адаптер)"]
        BatchAPI["Batch API<br/>(Загрузка и состояние заданий)"]
        JEVDriver["jev-driver<br/>(Нативные типизированные решения)"]
    end

    subgraph Local["Локальный инференс"]
        CpuMax["CPU-Max на хомлабе<br/>(Инференс на Intel N100)"]
        AdmytLlama["llama-server на admyt<br/>(Инференс на AMD EPYC)"]
        MacLlama["llama-server на Mac<br/>(Metal-инференс GGUF)"]
        Gliner["gliner-server<br/>(Извлечение информации)"]
    end

    subgraph Upstream["Внешние провайдеры инференса"]
        Vertex["Google Vertex AI<br/>(Резерв класса smart)"]
        BatchStorage["S3 медиа каталога<br/>(Временные фотографии)"]
        OpenRouter["OpenRouter<br/>(Класс smart: DeepSeek и батчи)"]
        AIStudio["Google AI Studio<br/>(Класс smart: gemini)"]
        Gonka["Gonka / OpenBroker<br/>(Классы standard и stupid)"]
        Hyperfusion["Hyperfusion<br/>(Primary и fallback модели)"]
        Dahl["Dahl / GonkaRouter<br/>(Дополнительные ветки пула)"]
        JevGonka["Gonka Proxy<br/>(Текстовые решения JEV)"]
        TypeSafe["TypeSafe API<br/>(Решения, изображения и Box)"]
    end

    HydraACP --> Router
    Agentrun --> MuseACP
    MuseACP --> Muse
    Muse --> Meta
    Agentrun --> Router
    Jev --> Router
    ApartmentsAPI --> Router
    DepotWorkers -->|Эмбеддинги изображений| Router
    ApartmentsWorker -->|Эмбеддинги текстов| Router
    ApartmentsWorker --> BatchAPI
    Knowledge --> Router
    Knowledge --> BatchAPI
    DepotWorkers --> BatchAPI
    BatchAPI -->|Фоновые строки standard| Router
    BatchAPI -->|Нативные батчи| HTTPDriver
    HTTPDriver --> OpenRouter
    OpenRouter -->|Чтение по подписанным HTTPS-ссылкам| BatchStorage
    DirectClient --> Router

    Router --> Balancer
    Balancer --> Engine

    Router -->|Strict JSON Schema| Structured
    Structured --> Engine
    Engine -->|Готовый strict-ответ| Structured
    Structured -->|Корректирующий запрос| Router
    Engine -->|NDJSON| JEVDriver
    JEVDriver --> JevGonka
    JEVDriver --> TypeSafe
    Engine -->|NDJSON embeddings| EmbeddingsDriver
    EmbeddingsDriver -->|OpenAI-совместимый HTTP| CpuMax
    EmbeddingsDriver -->|HTTP через Yggdrasil| AdmytLlama
    EmbeddingsDriver -->|OpenAI-совместимый HTTP через SSH-туннель| MacLlama
    Engine -->|NDJSON| HTTPDriver
    HTTPDriver --> Gliner
    HTTPDriver --> Vertex
    HTTPDriver --> AIStudio
    HTTPDriver --> Gonka
    HTTPDriver --> Hyperfusion
    HTTPDriver --> Dahl
```

### Флоу 4: Наблюдаемость (Observability Flow)

Сбор числовых метрик и структурированных событий со всех сервисов и хоста
без раскрытия внутренних компонентов наружу.

```mermaid
flowchart TD
    subgraph Sources["Источники телеметрии"]
        SystemdUnits["Systemd сервисы<br/>(caddy, llm-gateway, etc.)"]
        LLMGateway["llm-gateway<br/>(Эндпоинт метрик и логи)"]
        Knowledge["knowledge<br/>(Эндпоинт метрик API и очередей)"]
        CpuMax["CPU-Max<br/>(Журнал сервера)"]
        NodeStatus["node-status<br/>(Сборщик системных метрик)"]
    end

    subgraph Pipeline["Пайплайн сбора"]
        Prometheus["Prometheus<br/>(Хранилище временных рядов)"]
        Alloy["Grafana Alloy<br/>(Сборщик логов journald)"]
        Loki["Loki<br/>(Хранилище логов с поиском по request_id)"]
    end

    subgraph Visualization["Визуализация и доступ"]
        Grafana["Grafana<br/>(Дашборды сервисов и хоста)"]
        Authentik["Authentik<br/>(SSO аутентификация через OIDC)"]
        Operator["Оператор / Инженер"]
    end

    NodeStatus -- "Опрашивает статус юнитов" --> SystemdUnits
    Prometheus -- "Скрейпит метрики" --> NodeStatus
    Prometheus -- "Скрейпит метрики" --> LLMGateway
    Prometheus -- "Скрейпит метрики" --> Knowledge
    Alloy -- "Читает journald логи" --> CpuMax

    Alloy -- "Читает journald логи" --> SystemdUnits
    Alloy -- "Извлекает structured events" --> LLMGateway
    Alloy -- "Отправляет распарсенные логи" --> Loki

    Grafana -- "PromQL запросы" --> Prometheus
    Grafana -- "LogQL запросы" --> Loki
    Grafana -- "Авторизация пользователей" --> Authentik

    Operator --> Grafana
```

### Флоу 5: GitOps, кэширование и транспортная сеть

Синхронизация конфигурации ноды из P2P сети Radicle и GitHub, нормализация истории
в `comin`, локальные кэши пакетов и удалённое управление нодой через Reticulum.

```mermaid
flowchart TD
    subgraph Remotes["Удалённые репозитории"]
        RadicleRemote["Radicle Seed Network<br/>(P2P Git)"]
        GitHubRemote["GitHub Mirror<br/>(Fallback)"]
    end

    subgraph NodeGitOps["GitOps ноды"]
        RadicleNode["radicle-node<br/>(Локальное P2P хранилище)"]
        CominSync["comin-source-sync<br/>(Нормализатор веток)"]
        CominRepo["Локальный comin репозиторий<br/>(/var/lib/comin)"]
        CominRunner["comin<br/>(Применение NixOS конфигурации)"]
    end

    subgraph CachePlane["Плоскость кэширования"]
        GitCache["git-cache-proxy<br/>(Кэш HTTP git clone)"]
        Verdaccio["Verdaccio<br/>(Кэш пакетов npm)"]
    end

    subgraph TransportNetwork["Транспортная сеть Reticulum"]
        RNS["Reticulum Network Stack<br/>(TCP интерфейсы к публичным peers)"]
        Rnsh["rnsh<br/>(Удалённый терминал администрирования)"]
        MeshBus["MeshBus<br/>(Децентрализованная Pub/Sub шина)"]
    end

    RadicleRemote <--> RadicleNode
    RadicleNode --> CominSync
    GitHubRemote -. "Резервный источник" .-> CominSync
    CominSync --> CominRepo
    CominRepo --> CominRunner
    CominRunner -- "Переключает систему" --> NodeGitOps

    GitCache -. "Ускоряет клонирование" .-> CominRunner
    Verdaccio -. "Ускоряет npm сборки" .-> CominRunner

    Rnsh --> RNS
    MeshBus --> RNS
```

## Модель сборки

В репозитории один flake и один lock-файл. Корневой [flake.nix](./flake.nix) выбирает `nixpkgs`,
внешние зависимости и собирает `nixosConfigurations`. Локальные каталоги из `hardware/`,
`modules/`, `profiles/` и `packages/` подключаются к нему как inputs с `flake = false`; собственных
`flake.nix` и lock-файлов у этих слоёв нет.

Конкретная нода — обычный NixOS-модуль в `nodes/<name>/default.nix`. Корневой flake соединяет его
с hardware, `disko`, общими модулями и выбранными профилями. Благодаря этому изменение любого
локального слоя и конфигурации ноды фиксируется одним корневым lock-файлом, а `comin` не может
увидеть устаревший lock вложенного flake.

Зависимости модулей передаются через типизированные опции:

- пакеты `rns-server` и `rnsh` предоставляет `pkgs.lattice` из корневого overlay; опции
  `lattice.rns-server.package` и `lattice.rnsh.package` имеют тип `types.package` и могут быть
  переопределены нодой;
- значения портов берутся профилями из `profiles/networking/ports.nix`, а результирующие опции
  имеют тип `types.port` и также допускают переопределение;
- `profiles/base` содержит общий unfree-предикат для пакетов Reticulum, GitOps через `comin` и
  базовое обслуживание Nix store.

Скрытые module arguments для пакетов и портов не используются. Разные версии `nixpkgs` внутри
одного checkout сознательно не поддерживаются: вся текущая сеть обновляется атомарно через один
flake. Граница внешнего репозитория ноды будет добавлена в F5 как односторонняя зависимость внешней
ноды от экспортируемых `nixosModules` и overlay Lattice.

## Распространение source и GitOps

Репозиторий Lattice публикуется одновременно в GitHub и публичной сети Radicle под RID
`rad:z3AqC22BKQ5Gnrkw49N7PGJa91G6L`. Public identity и Git history — разные слои: visibility и
делегаты задаются подписанным Radicle identity document, а `main` остаётся обычной Git-веткой.

На ноде `radicle-node` хранит реплику как bare repository в
`/var/lib/radicle/storage/<RID без rad:>`. Сервис `lattice-comin-source-sync` читает этот локальный
путь и GitHub, а `comin` получает уже нормализованный bare repository из
`/var/lib/comin/source/repository`. Используется bare path, а не `rad://`: системный сервис не
зависит от custom helper `git-remote-rad` и не ставит `radicle-httpd` в критический путь.

Нормализатор сохраняет fast-forward историю даже после force-push upstream. При non-fast-forward
он создаёт локальный merge-коммит: первый parent — предыдущий нормализованный head, второй — новый
source commit, tree — в точности tree нового source commit. Если Radicle и GitHub расходятся,
приоритет имеет Radicle; если один head является предком другого, выбирается более новый.

Первичная конфигурация чистой ноды приходит из installer checkout или GitHub. После запуска
Radicle сервис `radicle-seed-lattice` с default policy `block` разрешает только RID Lattice со
scope `followed` и повторяет fetch, пока публичная реплика не станет доступна. До появления
storage нормализатор использует GitHub fallback. `/var/lib/radicle` и `/var/lib/comin` сохраняются
на ephemeral-root ноде.

Рабочий checkout может иметь локальный remote `publish` с двумя push URL — Radicle и GitHub.
Такая публикация не атомарна: частичный успех требует сверки и повторного push. Настройка remote и
операционная процедура описаны в [DEPLOYMENT.md](./DEPLOYMENT.md#публикация-в-radicle-и-github).

## Прикладной HTTP ingress

Локальные HTTP-сервисы, доступные клиентам ноды, следуют единому контракту:

```text
http://<service>.<node-name>.local/
```

Каждое такое имя публикуется через mDNS/Avahi и обслуживается на стандартном HTTP-порту `80`.
Единственный внешний listener на этом порту принадлежит Caddy из профиля
[`tcp-gateway`](./profiles/tcp-gateway/README.md). Caddy выбирает сервис по HTTP-заголовку `Host` и
либо формирует ответ самостоятельно, либо проксирует запрос на backend, привязанный к loopback.
Backend-порты не открываются в firewall и не являются частью клиентского API. Клиенты не должны
использовать IP ноды, ручной `Host` или внутренний порт backend вместо канонического mDNS-имени.

Опционально (`lattice.tcp-gateway.meshDomain` профиля `tcp-gateway`) тот же набор
сервисов обслуживается параллельно на адресе `http(s)://<service>.<meshDomain>/` для
доступа из Yggdrasil-сети. DNS `*.meshDomain` ведёт на yggdrasil-адрес ноды
(`200::/7`), достижимый через публичные peers. Сервисы из `meshExclude` mesh-адрес
не получают (остаются только на `*.local`) — механизм для сервисов, которые по политике
конкретной ноды нельзя открывать извне. На `mytecor-homelab` на mesh выпущены в том числе
Grafana (защищена за Authentik, F14 — нативный OIDC) и `llm-gateway` (без client-auth,
доступ виден только доверенным участникам yggdrasil-сети).
Mesh-схема `http` по умолчанию; с Cloudflare-токеном — `https` (DNS-01 ACME).

Первый прикладной payload — JSON endpoint `status.<node>.local` из
[`profiles/app-services`](./profiles/app-services/README.md). Его обслуживает директива Caddy
`respond`, без отдельного backend-процесса и состояния; Avahi публикует service-specific hostname
в mDNS. Для будущих динамических приложений этот профиль остаётся точкой композиции, а Caddy —
единственным внешним ingress.

Интерактивный ACP-сервис Pi использует тот же контракт как WebSocket: `ws://acp.<node>.local/`
через Caddy из [`profiles/tcp-gateway`](./profiles/tcp-gateway/README.md), при этом
[`hydra-acp daemon`](./modules/pi-acp-daemon/README.md) слушает только loopback, а все сессии живут
в одном daemon. Внутренний Hydra-path `/acp` и внутренний token остаются деталью loopback upstream
(Caddy-rewrite) и не видны клиенту; клиентское соединение — чистый ACP WebSocket с subprotocol
`acp.v1`. Daemon и его session metadata описаны в
[f8-06](./roadmap/f8-pi-runtime/f8-06-network-acp-daemon.md) и в
[`modules/pi-acp-daemon`](./modules/pi-acp-daemon/README.md).

## Выполнение durable задач

Текущий single-agent baseline зафиксирован в
[TASK_EXECUTION.md](./TASK_EXECUTION.md). Git хранит immutable revisions постановок `task.md` и
terminal results; `meshbus` переносит сообщения между узкими сервисами; `r1s` выполняет OCI
workloads; `git-watchd` сообщает об изменениях Git revisions; `taskd` reconciles actionable tasks;
`agentd` ведёт ACP execution и verification loop.

В baseline нет общего controller, отдельного `workd`, Lattice-owned queue, scheduler, worker registry,
heartbeat и execution leases. Runtime state сервисов, конкретный r1s execution и ACP
session считаются ephemeral. После сбоя незавершённая задача восстанавливается из Git и
возможностей logical run в r1s.

Дальнейшая цель — [автономный процесс фич и задач](./roadmap/AGENT_WORKFLOW.md): локальный
`taskd` CLI, reconciliation в распределённых `agentd`, контролируемый Git trunk и отдельный
кворумный слой. r1s сохраняет ответственность только за контейнеры; review не зависит от
Radicle, а выбор Gerrit или собственного приёма остаётся открытым. Будущий контракт не следует
выводить из ограничений terminal-result parser текущего baseline.

## LLM gateway

Нативные endpoints `/v1/systemone` и `/v1/decisions` обслуживают модель `jev`.
Gonka и TypeSafe входят в один tier с существующим профилем `balanced`; текстовые
запросы балансируются между доступными провайдерами, а изображения, `box` и
long-context заранее ограничивают пул совместимыми targets. Отдельный `jev-driver`
адаптирует форматы провайдеров и проверяет ответы до выбора победителя. TypeSafe
включается при наличии предусмотренного agenix-секрета; содержимое ключа gateway
получает только через runtime credentials. Подробнее — в
[описании пакета](./packages/llm-gateway/README.md).


Runtime собирается из закреплённой ревизии отдельного
[репозитория llm-gateway](https://github.com/mytecor/llm-gateway) через
[пакет Lattice](./packages/llm-gateway/package.nix). Core владеет ingress,
маршрутизацией и Strict Structured Outputs; отдельный `http-driver` выполняет
HTTP/SSE-запросы через Bifrost Core и обменивается с gateway по NDJSON.
Конфигурация модуля использует нативное поле `rules`.
 Legacy `mxyhi/token_proxy` (input `token-proxy-src`,
package, patches и spike-тест) удалён из активной конфигурации после подтверждённого cutover;
исторические findings [f7-01](./roadmap/f7-llm-gateway/f7-01-token-proxy-spike.md),
[f7-05](./roadmap/f7-llm-gateway/f7-05-research-gateway-alternatives.md) и
[f7-06](./roadmap/f7-llm-gateway/f7-06-go-lip-gonka-cutover.md) сохранены неизменными.

Исторический выбор runtime закреплён в
[f7-07](./roadmap/f7-llm-gateway/f7-07-bifrost-go-proxy.md). Теперь отдельный HTTP-драйвер
использует Bifrost через Go API как provider execution library. Bifrost отвечает за
provider-specific adapters, schema conversion, streaming transport и поддерживаемую им
инфраструктуру; Lattice владеет OpenAI-compatible ingress, логическими моделями, model discovery
policy и композицией маршрутов. Parallel race реализуется над отдельными вызовами Bifrost, а не
форком Bifrost, внешним proxy перед его HTTP gateway или dynamic plugin с рекурсивным вызовом.

Стабильная клиентская граница независимо от runtime — OpenAI-compatible API с отдельным gateway
credential и набором logical models `stupid`, `standard`, `smart`. Provider credentials
и реальные model IDs существуют только внутри runtime-конфигурации gateway.

`/v1/models` принадлежит Lattice proxy и публикует только три логических имени. Входящий model
ID преобразуется в native target до вызова Bifrost, а исходное logical имя восстанавливается во
всех ответах и безопасных ошибках. Provider identity, native IDs, внутренние URLs и route selectors
не входят в клиентскую поверхность. Непубличные upstream keys подаются отдельно от client key.

Provider-конфигурация разделяет `inference_url` и опциональный `models_url`. Поэтому
`api.openbroker.gonka.gg/v1` может обслуживать inference, а каталог того же provider загружаться с
`proxy.gonka.gg/v1/models`. Если `models_url` отсутствует, gateway выводит catalog endpoint как
`${inference_url}/models`; явный URL остаётся способом использовать независимый источник.
`inference_url` задаёт полный путь до OpenAI-совместимой точки входа, включая версионный сегмент:
gateway добавляет только операцию (`/chat/completions`), не вставляя `/v1` автоматически, так что
provider может хостить API под произвольным маршрутизированным префиксом. Discovery provider-scoped:
каждый provider владеет собственным last-known-good snapshot, а точная валидация native ID против
каталога конкретного provider выполняется перед dispatch.

Маршрут строится из плоского упорядоченного `routing_rules` pipeline. Каждый rule выполняет одно
action с одной ответственностью, а compiled route отделён от внешних rules: кандидатный pool,
ranking, dispatch batches, retry/hedge schedule, semaphore limits, lease, balance и affinity state
компилируются в отдельную структуру. Канонический порядок actions:
`map → rank → lease | balance → affinity → race → retry → hedge → semaphore → timeout`, за которым
может следовать опциональный второй stage `map → rank → fallback`.

`map` связывает один native model ID с явным набором provider IDs и добавляет готовые
target-пары `(provider ID, native model)` в pending pool; `rank` сортирует pool по priority, а
route-creating action (`race` или `fallback`) сохраняет immutable snapshot. Провайдеры остаются
registry: rules ссылаются только на стабильные provider IDs, а access group больше не является
routing identity. `lease` поднимает текущего победителя в начало ranking, продлевается успешным
ответом и освобождается по настроенным hard failures либо после последовательных превышений
meaningful TTFT. `balance` (f7-13) добавляет runtime-выбор провайдера до race: пока race выбирает
first-responder, победитель всегда самый быстрый, какой бы порядок/вес ни задать, поэтому
равномерное распределение достигается только при `race count = 1`. Стратегии `round_robin`
(курсор per-route по здоровым кандидатам), `adaptive` (weighted-random по `score(p) = base(p) ×
health(p)`, где `health(p) ∈ [0,1]` — доля ошибок относительно `error_budget` + фактор лёгкости
EWMA TTFT) и `weighted` (только статические веса). Health state per-provider живёт в памяти
процесса и питается из scheduler в тех же точках, что cooldown и lease; провайдер на/за
`error_budget` исключается, при всех нездоровых кандидатах выбор fail-open к базовому порядку.
`balance` и `lease` на одном route взаимоисключаемы (fail fast), `affinity` совместим
(балансировка только для unpinned запросов). `affinity` закрепляет stateful Responses chain (по
`conversation` /
`previous_response_id`) за вернувшим её provider и fail-closed при его отказе; Chat affinity
никогда не получает. `race` запускает только top-`count` unused targets; `retry`
`scope = "next"` берёт следующие unused targets и не повторяет provider; явное правило `hedge`
без `after` запускает резервный batch, когда все активные primary branches превысили
адаптивный p95 задержки. Отдельная статистика `(provider, native model, streaming mode)`
прогревается на 20 успешных измерениях; до прогрева действует обычный timeout без hedge.
Streaming измеряется до первого meaningful event, non-streaming — до полного ответа.
Отменённые медленные losers и таймауты после порога учитываются как неполные наблюдения;
клиентские отмены нейтральны. После пяти минут без пригодных наблюдений профиль
прогревается заново. Цель — около 5% превышений при стабильной нагрузке, без жёсткого
лимита дополнительных вызовов; `semaphore` ограничивает
суммарные/одновременные/на-провайдера upstream calls во всём request, включая fallback;
`timeout` ограничивает primary, backoff и fallback одним абсолютным deadline. Retry следующей
wave разрешён, только когда все ошибки завершившейся active wave входят в `retry.on`; итоговый
класс ошибки выбирается детерминированно. В
streaming победитель выбирается по первому meaningful content, reasoning или tool-call event;
отменённые losers не влияют на cooldown и lease. После winner, client cancellation, timeout или
исчерпания semaphore budget новые upstream calls не стартуют.

В production все настроенные Gonka providers входят в primary `map` классов `stupid` и `standard`,
ранжируются по priority (hyperfusion 100, gonka-proxy 50, gonka-openbroker 40, gonka-api 30, dahl
20, gonkarouter 10), а race/retry/hedge потребляют топ-2 и по одному следующему unused target при
целевом semaphore `max_calls = 4`, `max_in_flight = 3`, `max_calls_per_provider = 1` — один запрос
никогда не создаёт больше четырёх upstream calls, больше трёх concurrent calls или повторный
call к одному provider. Для `standard` второй stage даёт Hyperfusion второй catalog alias
(`gonka/deepseek-ai/DeepSeek-V4-Flash-0731`): локальное отсутствие первичного alias в каталоге
классифицируется как `model_not_found` и переводит выполнение на fallback без
лексикографической подстановки произвольной модели. Provider с retryable failure получает
cooldown и временно пропускается; если охлаждаются все ветки, gateway fail-open пробует pool
снова. `smart` отображается на `deepseek/deepseek-v4.1-flash-1017` через OpenRouter при наличии `llm-provider-openrouter.age` (или на `gemini-3.8-flash` через Google Vertex AI с зафиксированным
уровнем thinking `medium` как исходный носитель); у каждого upstream свой credential. Квота, health и cooldown
учитываются независимо, но для клиента логические модели образуют единый контракт. Legacy `race accessGroups`,
отдельный `models` registry и access-group routing удалены.

Executable spike [f7-01](./roadmap/f7-llm-gateway/f7-01-token-proxy-spike.md) остаётся историческим
подтверждением требуемого поведения и источником regression tests. NixOS-модуль, безопасная сборка
runtime config и resilience contract из f7-02–f7-04 работают на собственном Bifrost-based proxy
([f7-07](./roadmap/f7-llm-gateway/f7-07-bifrost-go-proxy.md)); старые package, patches, input и
runtime-specific legacy config удалены после подтверждённого прямого cutover
([f7-08](./roadmap/f7-llm-gateway/f7-08-remove-token-proxy.md)).

### Контракт логических моделей

Клиентская поверхность содержит три имени. Logical model registry выводится runtime из успешно скомпилированных executable plans, а не из отдельного конфигурационного списка:

| Имя | Семантика (native через `map`) |
| --- | --- |
| `stupid` | `MiniMaxAI/MiniMax-M2.7`, назначен всем provider primary stage; дешёвые и простые шаги. |
| `standard` | `deepseek-ai/DeepSeek-V4-Flash-0731` в primary stage, плюс `model_not_found`-fallback на `gonka/deepseek-ai/DeepSeek-V4-Flash-0731` (Hyperfusion); основной рабочий класс. |
| `smart` | `deepseek/deepseek-v4.1-flash-1017` через OpenRouter (или `gemini-3.8-flash` через Google Vertex AI); сложные и мультимодальные задачи. |

Mappings можно менять без изменения клиента, если новое назначение сохраняет смысл класса,
поддерживает нужный OpenAI-compatible protocol и проходит контрактные/resilience checks. Изменение
цены, provider ID, priority или fallback внутри класса не меняет API. Перенос модели в другой класс
является изменением эксплуатационной политики и требует проверки качества, но не нового имени.

Runtime проверяет, что `/v1/models` не включает upstream prefixes: каждый advertised ID выводится
из скомпилированного плана и имеет явный `map(native, providers)`. Неизвестное или
provider-specific имя отклоняется с 404 до обращения
к upstream. Ошибки клиентской авторизации остаются 401; исчерпание retry/fallback возвращает
gateway error без credentials и без раскрытия внутреннего model ID. Native/provider данные не
попадают в client responses, SSE и безопасные ошибки.

## Стираемый root

Ноды Lattice должны поддерживать стираемый (ephemeral) root, при котором корневая файловая система
пересоздаётся при загрузке, а явно выбранное состояние хранится отдельно. Эта возможность
подключается опциональным переиспользуемым NixOS-модулем `modules/ephemeral-root`, а не встраивается
жёстко в hardware-модуль, общий профиль или конфигурацию конкретной ноды.

Границы ответственности разделены следующим образом:

- `modules/ephemeral-root` реализует пересоздание root и задаёт минимальный общий persistence;
- `nodes/<name>/disko.nix` описывает устройство, файловую систему и subvolumes конкретной ноды;
- `nodes/<name>/config.nix` расширяет persistence данными и идентичностями сервисов этой ноды;
- нода без подходящего storage или без требования к стираемому root может не подключать модуль.

Таким образом, поддержка стираемого root остаётся модульной и пригодной для разных нод, а детали
диска и набор сохраняемых данных не протекают в общий механизм.

Persistence не означает, что каждая идентичность обязана быть вечной. Нода сохраняет только те
ключи и данные, стабильность которых является частью её контракта. До включения сетевых сервисов
Reticulum identity первой ноды могла быть пересоздана при миграции. После публикации постоянного
destination соответствующий закрытый ключ становится частью сохраняемого состояния или
восстанавливается из `agenix` secret.

## Идентичность узла

Идентичность Lattice-ноды — составная. Стабильное имя `nodes/<name>` связывает конфигурацию и
набор публичных идентификаторов подсистем, но не является криптографическим ключом. Универсального
host-ключа или мастер-ключа, из которого выводятся остальные ключи, нет: каждая граница доверия
получает независимую ключевую пару и отдельный жизненный цикл.

| Идентификатор | Что подтверждает | Хранение закрытой части |
| ------------- | --------------- | ----------------------- |
| age recipient ноды | Право расшифровывать назначенные ноде secrets | Отдельный ключ в `/persist`; передаётся один раз при bootstrap |
| SSH host key | Подлинность OpenSSH-сервера | Генерируется независимо и сохраняется в `/persist` |
| Reticulum identity | Подлинность и стабильный адрес конкретного RNS-сервиса | Отдельный файл сервиса; сохраняется или доставляется через `agenix`, если destination должен быть постоянным |
| Radicle key | Подлинность и подпись Radicle-ноды | Отдельный ключ Radicle; способ доставки определяется профилем сервиса |

Одна Reticulum identity может обслуживать несколько destinations внутри одной границы доверия,
но административный `rnsh`, транспортный экземпляр и прикладные сервисы по умолчанию не делят
закрытый ключ. Reticulum Network Identity является общей учётной записью сетевого домена, если
такая схема будет выбрана в F3, и не обозначает отдельную Lattice-ноду.

SSH-ключ администратора обозначает оператора: он может быть ключом доступа и recovery recipient,
но не входит в идентичность ноды. Публичные ключи, fingerprints, Reticulum destination hashes и
Radicle DID/NID можно хранить в Git рядом с конфигурацией ноды; закрытые ключи там не хранятся.

При первичной установке передаётся только age-ключ. Остальные закрытые ключи либо генерируются на
ноде и явно добавляются в persistence, либо хранятся как `.age`-файлы и расшифровываются `agenix`
для конкретного сервиса. Ротация одного ключа не меняет имя ноды и не требует замены остальных
ключей, если они не были затронуты компрометацией.

## Секреты

Для управления секретами выбран `agenix`. Зашифрованные `.age`-файлы можно хранить рядом с
конфигурацией ноды в `nodes/<name>/secrets/` и публиковать вместе с репозиторием. Целевая схема:
корневой flake подключает модуль `agenix`, конфигурация ноды объявляет `age.secrets`, а сервисы
получают только пути `config.age.secrets.<name>.path` к расшифрованным runtime-файлам.

Открытый текст секретов не должен попадать в Nix store, Nix-выражения или Git. В частности,
runtime-секреты нельзя создавать через `pkgs.writeText`: этот механизм допустим только для явно
тестовых значений в шаблонной ноде `nodes/example`.

При bootstrap на ноду ровно один раз передаётся закрытый ключ расшифрования. Для уже доступной
машины ключ передаётся удалённо по существующему SSH-каналу до переключения системы; bootstrap не
должен требовать ввода Wi-Fi или настройки административного доступа на локальной консоли.

Первая нода `mytecor-homelab` использует отдельный age-ключ в
`/persist/var/lib/lattice/age/identity`; существующий SSH-ключ администратора является recovery
recipient. Это первый экземпляр общей модели: age-ключ не используется для SSH, Reticulum, rnsh
или Radicle. Зашифрованные файлы должны иметь как минимум получателя ноды и отдельного
recovery-получателя администратора, чтобы потеря одной ноды не блокировала ротацию секретов.

`sops-nix` в Lattice не используется. `agenix` выбран потому, что его модель age-получателей и
runtime-файлов напрямую соответствует pull-based обновлениям и уже существующим файловым опциям
модулей, например `lattice.wireless.networks.*`.

Input и NixOS-модуль `agenix` подключены; первые Wi-Fi secrets `mytecor-homelab` зашифрованы для
ключа ноды и recovery-ключа администратора и проверяются сборкой.

## Ротация и отзыв

Плановая ротация age выполняется с временным перекрытием получателей: сначала шифротексты читаются
старым и новым ключами, затем проверенный новый ключ устанавливается атомарно на `/persist`, и
только после проверки старый получатель исключается. Правила `secrets.nix` и соответствующие
шифротексты публикуются вместе; один лишь список получателей не меняет доступ к существующим файлам.
Recovery-получатель сохраняется на каждом этапе. Откат требует согласованных ключа и шифротекстов.

При компрометации новое доверие на захваченную систему не переносится: нода изолируется, её права
отзываются на доверенных участниках, а раскрытые значения секретов и затронутые сервисные ключи
заменяются. Старый age-ключ продолжает читать доступные ему версии из истории Git. Исключение
age-получателя не заменяет отзыв SSH/rnsh-доступа или изоляцию транспорта; единого механизма
криптографического исключения ноды из всех подсистем сейчас нет.

Команды, проверки, порядок публикации через `comin`, особенности Wi-Fi-only homelab и границы
ещё не развёрнутых сервисов описаны в [KEY_MANAGEMENT.md](./KEY_MANAGEMENT.md).

## Удалённая отладка браузера через Moli

[Профиль Moli](./profiles/moli/README.md) публикует отдельный headless-браузер
по `http://browser.<node>.local/`. Moli запускается с `--layout --resource`,
чтобы DevTools мог получать геометрию, скриншоты и screencast. Caddy проверяет
сессию Authentik для DevTools, HTTP discovery и WebSocket. При настроенном файле
ключей Caddy передаёт Bearer-запросы к CDP на проверку в `browser-ingress`.
Loopback-only ingress переписывает endpoint-поля discovery
на адрес внешнего сайта с правильной схемой `ws`/`wss` и проксирует CDP upgrade.
Общий [browser-ingress](./packages/browser-ingress/README.md) собирается отдельно
от пакета Moli и обслуживает оба браузера.
Корневой адрес показывает выбор браузера без обращения к backend.
Маршрут `/moli/` через discovery выбирает существующий page и открывает стандартный
[Chrome DevTools frontend](./packages/devtools-frontend/README.md) на том же сайте.
Frontend обслуживается ingress как статические ресурсы; его WebSocket использует
тот же origin и ту же сессию Authentik. Для Chrome не нужны SSH-туннель и ручной
URL `devtools://…?ws=…`. Discovery и WebSocket Moli используют префикс `/moli`;
CDP endpoints без префикса недоступны.
Вкладки и cookies Moli временные. Jev обращается к Foxbridge/Camoufox.
Тестовый маршрут `/foxbridge/` открывает тот же frontend для Camoufox:
HTTP discovery и WebSocket проксируются в Foxbridge с отдельным префиксом
и общей для двух браузеров проверкой доступа. Page WebSocket Foxbridge привязан к CDP-сессии вкладки;
корневые сообщения передаются как стандартные JSON text frames.
Поддержка панелей ограничена реализацией Foxbridge; маршрут не означает
полную совместимость Chrome DevTools. Профиль запускает Camoufox в headless-режиме
с прямым аппаратным EGL/GPU рендерингом (`/dev/dri/renderD128`) и аппаратным декодированием видео
через VA-API/FFmpeg; отдельный X-сервер не требуется. В Juggler screencast размер CSS viewport
передаётся отдельно от размера JPEG; Foxbridge использует его для CDP metadata,
чтобы уменьшение изображения не смещало ввод. Кадр снимается с видимого viewport,
включая fixed elements, а не с начала документа независимо от прокрутки.
Повторные точки движения в одном
пикселе пропускаются, а потеря renderer ack освобождает очередь ввода с ошибкой.

```mermaid
flowchart LR
    Debugger["Chrome DevTools<br/>(Удалённая отладка)"]
    SDK["CDP SDK<br/>(Автоматизация)"]
    Caddy["Caddy<br/>(HTTP и WebSocket ingress)"]
    Authentik["Authentik<br/>(ForwardAuth)"]
    Ingress["browser-ingress<br/>(DevTools, CDP proxy и проверка API-ключей)"]
    Moli["Moli<br/>(DOM, JavaScript и рендеринг)"]
    Foxbridge["Foxbridge<br/>(Тестовый CDP-прокси)"]
    Camoufox["Camoufox<br/>(Firefox браузер)"]
    SDK <--> Caddy
    Debugger <--> Caddy
    Caddy --> Authentik
    Caddy <--> Ingress
    Ingress <--> Moli
    Ingress <--> Foxbridge
    Foxbridge <-->|Juggler: ввод и screencast| Camoufox
```

### Локальные мультимодальные embeddings

OpenAI embeddings и Google `embedContent`/`batchEmbedContents` преобразуют вход
в типизированный контракт внутри gateway. Драйвер применяет task prompts,
сохраняет порядок частей и отправляет выбранному провайдеру OpenAI-совместимый
`POST /v1/embeddings`.

Модель `embedding` балансирует все модальности между
[CPU-Max](./modules/cpu-max/README.md) на Intel N100, llama-server на VPS admyt через Yggdrasil и
[llama-server](./modules/llama-embeddings/README.md) на Mac через обратный
SSH-туннель. Gateway учитывает ожидаемое время ответа и доступность провайдеров.
Для OpenAI `/v1/embeddings` модель `embedding` подставляется по умолчанию.
llama-server освобождает веса после 20 минут простоя.

### Локальное извлечение информации

Маршрут `gliner` использует HTTP-драйвер шлюза и локальный
[gliner-server](./modules/gliner-server/README.md). Клиент передаёт нативную
`schema` в Chat Completions. Энкодер выполняется на Intel GPU.
