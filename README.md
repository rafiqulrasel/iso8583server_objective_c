# Objective-C ISO 8583 API Server

An Objective-C HTTP API server that parses ISO 8583 financial messages using a C parser (primary and secondary bitmaps), enforces idempotency with SQLite, queues work in RabbitMQ, processes messages asynchronously with a 4-worker pool, and enforces a strict 15-second timeout.

## Architecture

- **HTTP Server**: Embedded Mongoose server on port `8080` ([src/Server/HTTPServer.m](src/Server/HTTPServer.m))
- **ISO 8583 Parser**: C parser supporting primary/secondary bitmaps and `DE2`, `DE3`, `DE4`, `DE11`, `DE37`, `DE38`, `DE39`, `DE41`, `DE49`, `DE54`, `DE102` ([src/ISO8583/iso8583_parser.c](src/ISO8583/iso8583_parser.c))
- **Idempotency Store**: SQLite (`data/idempotency.sqlite3`) via [src/Idempotency/IdempotencyManager.m](src/Idempotency/IdempotencyManager.m)
- **Message Queue**: RabbitMQ (`iso8583.transactions`) using `rabbitmq-c` with publisher confirms ([src/RabbitMQ/RabbitMQClient.m](src/RabbitMQ/RabbitMQClient.m))
- **Worker Pool**: 4 concurrent worker threads with `prefetch = 1` and manual ACK ([src/Workers/WorkerPool.m](src/Workers/WorkerPool.m), [src/Workers/Worker.m](src/Workers/Worker.m))
- **Deadline Enforcement**: Strict 15-second timeout via [src/Utilities/DeadlineManager.m](src/Utilities/DeadlineManager.m)

## Prerequisites

Install dependencies on macOS (Homebrew):

```bash
brew install rabbitmq rabbitmq-c sqlite
brew services start rabbitmq
```

## RabbitMQ Setup

Create the virtual host, user, and permissions:

```bash
rabbitmqctl add_vhost iso8583_vhost
rabbitmqctl add_user iso8583_app 'CHANGE_ME_STRONG_PASSWORD'
rabbitmqctl set_permissions -p iso8583_vhost iso8583_app '.*' '.*' '.*'
```

## Build & Test

### Option 1: Using Make

Using the [Makefile](Makefile):

```bash
# Build the server binary (iso8583-server)
make build

# Build and run all unit tests
make test

# Remove compiled binaries
make clean
```

### Option 2: Build Manually with `clang`

```bash
# Build the API server (use /usr/local instead of /opt/homebrew on Intel macOS)
clang -fobjc-arc -framework Foundation -lsqlite3 \
  -I/opt/homebrew/include -L/opt/homebrew/lib -lrabbitmq \
  vendor/mongoose/mongoose.c \
  src/main.m \
  src/ISO8583/iso8583_parser.c \
  src/ISO8583/ISO8583Encoder.m \
  src/ISO8583/ISO8583Decoder.m \
  src/Idempotency/IdempotencyManager.m \
  src/RabbitMQ/RabbitMQClient.m \
  src/Utilities/DeadlineManager.m \
  src/Workers/Worker.m \
  src/Workers/WorkerPool.m \
  src/Server/HTTPServer.m \
  -o iso8583-server

# Build and run unit tests manually
clang -Wall -Wextra src/ISO8583/iso8583_parser.c tests/test_iso8583_parser.c -o test_iso8583 && ./test_iso8583

clang -fobjc-arc -framework Foundation \
  src/ISO8583/iso8583_parser.c \
  src/ISO8583/ISO8583Encoder.m \
  src/ISO8583/ISO8583Decoder.m \
  tests/test_iso8583_roundtrip.m \
  -o test_iso8583_roundtrip && ./test_iso8583_roundtrip
```

## Run the Server

Set the required RabbitMQ environment variables and start the binary:

```bash
RABBITMQ_HOST=127.0.0.1 \
RABBITMQ_PORT=5672 \
RABBITMQ_VHOST=iso8583_vhost \
RABBITMQ_USER=iso8583_app \
RABBITMQ_PASSWORD='CHANGE_ME_STRONG_PASSWORD' \
./iso8583-server
```

The server listens on `http://0.0.0.0:8080`. Press `Ctrl+C` (`SIGINT`/`SIGTERM`) for graceful shutdown.

### Environment Variables

| Variable | Default | Description |
| :--- | :--- | :--- |
| `RABBITMQ_HOST` | `127.0.0.1` | RabbitMQ broker hostname |
| `RABBITMQ_PORT` | `5672` | RabbitMQ AMQP port |
| `RABBITMQ_VHOST` | `iso8583_vhost` | RabbitMQ virtual host |
| `RABBITMQ_USER` | `iso8583_app` | RabbitMQ username |
| `RABBITMQ_PASSWORD` | *(required)* | RabbitMQ password |

## Sending Requests

### 1. Health Check

```bash
curl -s http://localhost:8080/health
```

### 2. Raw ISO 8583 Mode (`0200` → `0210`)

Send a raw ISO 8583 message inside `{"code":"..."}`. The server processes it through RabbitMQ and the 4-worker pool and waits up to 15 seconds to return `{"code":"0210..."}` (`Idempotency-Key` header is optional in this mode):

```bash
curl -s -X POST http://localhost:8080/api/v1/transactions \
  -H 'Content-Type: application/json' \
  -d '{"code":"0200F0200000008080000000000004000000164111111111111111010000000000050000000002ATM0000105012100200300400"}'
```

Response:

```json
{"code":"0210F02000000E8084000000000004000000164111111111111111010000000000050000000002000003000002A0125000ATM000010500201002050C00000485000012100200300400"}
```

If processing exceeds 15 seconds, the server cancels the request and returns HTTP `504` with `{"code":"TIMEOUT"}`.

### 3. Structured JSON Mode (Async `202 Accepted`)

```bash
curl -i -X POST http://localhost:8080/api/v1/transactions \
  -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: txn-0001' \
  -d '{"mti":"0200","fields":{"3":"000000","4":"000000050000","11":"777001"}}'
```

Replay the same `Idempotency-Key` and payload to retrieve the cached result (`200 OK`). Reusing a key with a different payload returns `409 Conflict`.

### 4. POS Transaction Endpoint (`POST /api/v1/pos/transaction`)

POS transactions use a separate endpoint and are handled differently from ATM/standard transactions:

- **Merchant scope**: uses `DEFAULT_POS_MERCHANT_ID` (default `POS-MERCHANT`) instead of `DEFAULT_MERCHANT_ID` (`DEMO-MERCHANT`).
- **Envelope metadata**: sets `"transactionType": "POS"` and `"channel": "POS"`.
- **ISO 8583 `0210` response differences**:
  - `DE37` (RRN): prefix `000004` + `DE11` (vs ATM `000003` + `DE11`)
  - `DE38` (Auth ID): `P01250` (vs ATM `A01250`)
  - `DE41` (Terminal ID): echoes request value or defaults to `POS00001`
  - **Omits `DE54`** (ATM additional/balance amounts)

```bash
# Raw ISO 8583 mode (returns {"code":"0210..."})
curl -s -X POST http://localhost:8080/api/v1/pos/transaction \
  -H 'Content-Type: application/json' \
  -d '{"code":"0200F0200000008080000000000004000000164111111111111111000000000000050000000002POS0000105012100200300400"}'

# Structured JSON mode (202 Accepted)
curl -i -X POST http://localhost:8080/api/v1/pos/transaction \
  -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: pos-0001' \
  -d '{"mti":"0200","fields":{"3":"000000","4":"000000050000","11":"777001","41":"POS00001"}}'
```

### 5. Inspect Idempotency Records

```bash
sqlite3 data/idempotency.sqlite3 \
  "SELECT merchant_id, idempotency_key, status, response_json FROM idempotency_records;"
```

## Docker Setup (Windows / macOS / Linux)

The repository includes a multi-stage [Dockerfile](Dockerfile) (Ubuntu 24.04 + GNUstep + `clang` + `rabbitmq-c` + `sqlite3`) and [docker-compose.yml](docker-compose.yml) that runs both **RabbitMQ** and **`iso8583-server`** on port `8080`.

1. Copy the environment template and set a strong password:
   ```bash
   cp .env.example .env
   ```
   *(On Windows PowerShell: `Copy-Item .env.example .env`)*

2. Build the image and start the stack on port `8080`:
   ```bash
   docker compose up -d --build
   ```

3. Verify the live service:
   ```bash
   docker compose ps
   curl -s http://localhost:8080/health
   ```
   - API Server: `http://localhost:8080`
   - RabbitMQ Management UI: `http://localhost:15672`

4. Stop or view logs:
   ```bash
   docker compose logs -f iso8583-server
   docker compose down
   ```

## CI/CD with GitHub Actions (Self-Hosted Windows Runner)

The workflow [.github/workflows/deploy-windows.yml](.github/workflows/deploy-windows.yml) automatically runs on every push to `main` (or manual trigger):

1. Pulls the latest code (`actions/checkout@v4`).
2. Builds the Docker image (`docker compose build --pull`).
3. Deploys RabbitMQ and `iso8583-server` live on port `8080` (`docker compose up -d --force-recreate`).
4. Verifies `http://localhost:8080/health`.

### Windows Runner Setup Steps

1. Install **Docker Desktop for Windows** (WSL2 backend enabled, Linux containers mode) and ensure PowerShell 7 (`pwsh`) is installed.
2. In your GitHub repo, go to **Settings → Actions → Runners → New self-hosted runner → Windows**, and run the provided PowerShell commands on your Windows machine to register and start the runner (with labels `self-hosted` and `Windows`).
3. In **Settings → Secrets and variables → Actions**, add the repository secret:
   - `RABBITMQ_PASSWORD`: strong password for RabbitMQ.
4. Push to `main` (or trigger **Actions → Build and Deploy on Windows (Port 8080) → Run workflow**). The service will build and go live at `http://localhost:8080`.

