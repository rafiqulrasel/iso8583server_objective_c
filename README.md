# Objective-C ISO 8583 WebSocket Server

An Objective-C server that accepts ISO 8583 financial messages over a single **WebSocket** transaction endpoint. Messages are parsed and encoded with a C library covering all **DE1–DE128** data elements (primary and secondary bitmaps), validated, deduplicated with SQLite idempotency, queued in RabbitMQ, and processed asynchronously by a 4-worker pool with a strict deadline.

## Architecture

- **WebSocket Server**: Embedded Mongoose server on port `8080` exposing `ws://<host>:8080/ws/transaction` ([src/Server/HTTPServer.m](src/Server/HTTPServer.m)). Only `GET /health` and `GET /` remain as plain HTTP for probes.
- **ISO 8583 Parser / Encoder**: C implementation with a full DE1–DE128 specification table (fixed, LL and LLL lengths; numeric, alpha and binary formats; primary and secondary bitmaps) ([src/ISO8583/iso8583_parser.c](src/ISO8583/iso8583_parser.c), [src/ISO8583/iso8583_parser.h](src/ISO8583/iso8583_parser.h))
- **Objective-C Codec**: `ISO8583Decoder` / `ISO8583Encoder` wrappers exposing field dictionaries keyed by decimal DE number ([src/ISO8583/ISO8583Decoder.m](src/ISO8583/ISO8583Decoder.m), [src/ISO8583/ISO8583Encoder.m](src/ISO8583/ISO8583Encoder.m))
- **Idempotency Store**: SQLite (`data/idempotency.sqlite3`) via [src/Idempotency/IdempotencyManager.m](src/Idempotency/IdempotencyManager.m)
- **Message Queue**: RabbitMQ (`iso8583.transactions`) using `rabbitmq-c` with publisher confirms ([src/RabbitMQ/RabbitMQClient.m](src/RabbitMQ/RabbitMQClient.m))
- **Worker Pool**: 4 concurrent worker threads with `prefetch = 1` and manual ACK ([src/Workers/WorkerPool.m](src/Workers/WorkerPool.m), [src/Workers/Worker.m](src/Workers/Worker.m))
- **Deadline Enforcement**: Processing deadline (default 15 seconds) via [src/Utilities/DeadlineManager.m](src/Utilities/DeadlineManager.m)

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

The server listens on `http://0.0.0.0:8080` and serves the WebSocket endpoint at `ws://localhost:8080/ws/transaction`. Press `Ctrl+C` (`SIGINT`/`SIGTERM`) for graceful shutdown.

### Environment Variables

| Variable | Default | Description |
| :--- | :--- | :--- |
| `SERVER_PORT` | `8080` | Port for the WebSocket endpoint and `/health` |
| `RABBITMQ_HOST` | `127.0.0.1` | RabbitMQ broker hostname |
| `RABBITMQ_PORT` | `5672` | RabbitMQ AMQP port |
| `RABBITMQ_VHOST` | `iso8583_vhost` | RabbitMQ virtual host |
| `RABBITMQ_USER` | `iso8583_app` | RabbitMQ username |
| `RABBITMQ_PASSWORD` | *(required)* | RabbitMQ password |
| `RABBITMQ_QUEUE` | `iso8583.transactions` | Queue name |
| `SQLITE_DB_PATH` | `data/idempotency.sqlite3` | SQLite idempotency database path |
| `REQUEST_TIMEOUT_SECONDS` | `15` | Processing deadline in seconds |
| `DEFAULT_MERCHANT_ID` | `DEMO-MERCHANT` | Merchant scope for standard/ATM transactions |
| `DEFAULT_POS_MERCHANT_ID` | `POS-MERCHANT` | Merchant scope for POS transactions |
| `WORKER_COUNT` | `4` | Number of worker threads |

## WebSocket Transaction Endpoint

Connect to:

```
ws://localhost:8080/ws/transaction
```

(`/ws` is accepted as an alias.)

### Request / Response Format

Client sends a JSON text frame containing the raw ISO 8583 message:

```json
{"code": "0200..."}
```

The server validates the message, waits for a worker to finish processing, and replies on the same socket:

```json
{"code": "0210..."}
```

On validation errors or failures the reply is still `{"code": "..."}` with an error text:

```json
{"code": "ERROR: <reason>"}
```

If processing exceeds the deadline the reply is:

```json
{"code": "TIMEOUT"}
```

Supported request MTIs: `0200` (financial request → `0210`) and `0100` (authorisation request → `0110`).

Optional fields in the request frame:

| Field | Description |
| :--- | :--- |
| `transactionType` | `"POS"` for POS flows; anything else is treated as standard/ATM |
| `merchantId` | Merchant scope (defaults to `DEFAULT_POS_MERCHANT_ID` for POS, `DEFAULT_MERCHANT_ID` otherwise) |
| `idempotencyKey` | Client-supplied deduplication key (max 128 chars). When omitted, a deterministic key is derived from a hash of `code` |

A socket may have multiple transactions in flight at once; each request receives its own reply frame.

### Idempotency

- An `idempotencyKey` can be used only once per merchant; it is never reprocessed. Reusing a key — even with the same `code` — is rejected with `{"code":"ERROR: Duplicate idempotency key"}`.
- Reusing the same key with a different `code` returns `{"code":"ERROR: Idempotency key conflict"}` (checked first).
- When no key is supplied, a deterministic key is derived from a hash of `code`; sending the same `code` again without a key is therefore also rejected as a duplicate.
- Records move through `PROCESSING` → `COMPLETED` / `FAILED` / `TIMEOUT` / `QUEUE_PUBLISH_FAILED`.

### POS vs Standard/ATM Responses

Response fields from the request are echoed into the response, then response-specific fields are applied:

| Field | POS (`transactionType: "POS"`) | Standard / ATM |
| :--- | :--- | :--- |
| `DE37` (RRN) | `000004` + request `DE11` | `000003` + request `DE11` |
| `DE38` (Auth ID) | `P01250` | `A01250` |
| `DE39` (Response code) | `00` | `00` |
| `DE41` (Terminal ID) | Echoed or default `POS00001` | Echoed |
| `DE54` (Additional amounts) | Omitted | `1002050C000004850000` |

`DE52` (PIN block) is never echoed back in a response.

### Health Check and Service Info

```bash
curl -s http://localhost:8080/health
curl -s http://localhost:8080/
```

### Example WebSocket Client (Node.js)

Node 22+ ships a built-in `WebSocket`:

```bash
node -e '
const ws = new WebSocket("ws://localhost:8080/ws/transaction");
ws.onopen = () => ws.send(JSON.stringify({
  code: "0200F0200000008080000000000004000000164111111111111111010000000000050000000002ATM0000105012100200300400"
}));
ws.onmessage = (e) => { console.log(e.data); ws.close(); };
'
```

Send a POS transaction by adding metadata:

```json
{"code": "0200...", "transactionType": "POS", "idempotencyKey": "pos-0001"}
```

### Inspect Idempotency Records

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
   - WebSocket endpoint: `ws://localhost:8080/ws/transaction`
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
