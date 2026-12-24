CC       := clang
OBJCFLAG := -fobjc-arc -framework Foundation
WARN     := -Wall -Wextra

HOMEBREW_PREFIX := $(shell brew --prefix 2>/dev/null || echo /opt/homebrew)
RABBITMQ_INC    := -I$(HOMEBREW_PREFIX)/include
RABBITMQ_LIB    := -L$(HOMEBREW_PREFIX)/lib -lrabbitmq

SERVER_BIN := iso8583-server
SERVER_SRC := \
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
	src/Server/HTTPServer.m

.PHONY: all build test clean

all: build

build: $(SERVER_BIN)

$(SERVER_BIN): $(SERVER_SRC)
	$(CC) $(OBJCFLAG) -lsqlite3 $(RABBITMQ_INC) $(RABBITMQ_LIB) $(SERVER_SRC) -o $(SERVER_BIN)

test: test_iso8583 test_iso8583_decoder test_iso8583_encoder test_iso8583_roundtrip
	./test_iso8583
	./test_iso8583_decoder
	./test_iso8583_encoder
	./test_iso8583_roundtrip

test_iso8583: src/ISO8583/iso8583_parser.c tests/test_iso8583_parser.c
	$(CC) $(WARN) src/ISO8583/iso8583_parser.c tests/test_iso8583_parser.c -o test_iso8583

test_iso8583_decoder: src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Decoder.m tests/test_iso8583_decoder.m
	$(CC) $(OBJCFLAG) $(WARN) src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Decoder.m tests/test_iso8583_decoder.m -o test_iso8583_decoder

test_iso8583_encoder: src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Encoder.m tests/test_iso8583_encoder.m
	$(CC) $(OBJCFLAG) $(WARN) src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Encoder.m tests/test_iso8583_encoder.m -o test_iso8583_encoder

test_iso8583_roundtrip: src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Encoder.m src/ISO8583/ISO8583Decoder.m tests/test_iso8583_roundtrip.m
	$(CC) $(OBJCFLAG) $(WARN) src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Encoder.m src/ISO8583/ISO8583Decoder.m tests/test_iso8583_roundtrip.m -o test_iso8583_roundtrip

clean:
	rm -f $(SERVER_BIN) test_iso8583 test_iso8583_decoder test_iso8583_encoder test_iso8583_roundtrip
