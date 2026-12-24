FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    clang \
    gnustep-devel \
    libgnustep-base-dev \
    libdispatch-dev \
    libblocksruntime-dev \
    librabbitmq-dev \
    libsqlite3-dev \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY vendor ./vendor
COPY src ./src

# Compile C sources and Objective-C sources using GNUstep Foundation
RUN set -e; \
    OBJC_FLAGS="$(gnustep-config --objc-flags)"; \
    BASE_LIBS="$(gnustep-config --base-libs)"; \
    clang -O2 -c vendor/mongoose/mongoose.c -o mongoose.o; \
    clang -O2 -c src/ISO8583/iso8583_parser.c -o iso8583_parser.o; \
    clang -O2 -fobjc-arc -fblocks $OBJC_FLAGS \
      src/main.m \
      src/ISO8583/ISO8583Encoder.m \
      src/ISO8583/ISO8583Decoder.m \
      src/Idempotency/IdempotencyManager.m \
      src/RabbitMQ/RabbitMQClient.m \
      src/Utilities/DeadlineManager.m \
      src/Workers/Worker.m \
      src/Workers/WorkerPool.m \
      src/Server/HTTPServer.m \
      mongoose.o \
      iso8583_parser.o \
      $BASE_LIBS \
      -ldispatch -lBlocksRuntime -lsqlite3 -lrabbitmq -lpthread \
      -o /app/iso8583-server

FROM ubuntu:24.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    gnustep-base-runtime \
    libgnustep-base1.29 \
    libdispatch0t64 \
    libblocksruntime0 \
    librabbitmq4 \
    libsqlite3-0 \
    curl \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY --from=builder /app/iso8583-server /app/iso8583-server

RUN mkdir -p /app/data

ENV RABBITMQ_HOST=rabbitmq \
    RABBITMQ_PORT=5672 \
    RABBITMQ_VHOST=iso8583_vhost \
    RABBITMQ_USER=iso8583_app

EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=5s --start-period=10s --retries=5 \
  CMD curl -fsS http://localhost:8080/health || exit 1

CMD ["/app/iso8583-server"]
