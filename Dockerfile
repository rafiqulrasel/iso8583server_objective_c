FROM ubuntu:24.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive
ENV GNUSTEP_PREFIX=/opt/gnustep
ENV PATH=/opt/gnustep/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Toolchain + system libraries needed to build libobjc2, libdispatch,
# GNUstep Base and the server itself.
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    git \
    cmake \
    ninja-build \
    make \
    clang \
    lld \
    pkg-config \
    libgnutls28-dev \
    libffi-dev \
    libicu-dev \
    libxml2-dev \
    libxslt1-dev \
    libssl-dev \
    libavahi-client-dev \
    zlib1g-dev \
    libcurl4-gnutls-dev \
    libpthread-workqueue-dev \
    libblocksruntime-dev \
    librabbitmq-dev \
    libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*

# The gnustep-2.x ABI requires the gold or lld linker.
RUN update-alternatives --install /usr/bin/ld ld /usr/bin/ld.lld 10

# --- libobjc2 (GNUstep Objective-C runtime with ARC + blocks support) ---
WORKDIR /build
RUN git clone --depth 1 --branch v2.3 --recurse-submodules \
      https://github.com/gnustep/libobjc2.git && \
    cmake -S libobjc2 -B libobjc2/build -G Ninja \
      -DCMAKE_C_COMPILER=clang \
      -DCMAKE_CXX_COMPILER=clang++ \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=$GNUSTEP_PREFIX \
      -DGNUSTEP_INSTALL_TYPE=NONE \
      -DEMBEDDED_BLOCKS_RUNTIME=ON \
      -DTESTS=OFF && \
    cmake --build libobjc2/build -j && \
    cmake --install libobjc2/build

# --- libdispatch (GCD) ---
RUN git clone --depth 1 --branch swift-6.4.4-RELEASE \
      https://github.com/swiftlang/swift-corelibs-libdispatch.git && \
    cmake -S swift-corelibs-libdispatch -B libdispatch/build -G Ninja \
      -DCMAKE_C_COMPILER=clang \
      -DCMAKE_CXX_COMPILER=clang++ \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=$GNUSTEP_PREFIX \
      -DBUILD_TESTING=OFF \
      -DENABLE_SWIFT=OFF \
      -DINSTALL_PRIVATE_HEADERS=1 && \
    cmake --build libdispatch/build -j && \
    cmake --install libdispatch/build

# --- gnustep-make ---
RUN git clone --depth 1 --branch make-2_9_4 \
      https://github.com/gnustep/tools-make.git && \
    cd tools-make && \
    CC=clang CXX=clang++ ./configure \
      --prefix=$GNUSTEP_PREFIX \
      --with-library-combo=ng-gnu-gnu \
      --with-runtime-abi=gnustep-2.2 \
      --with-libdir=lib && \
    make -j"$(nproc)" install

# --- GNUstep Base (Foundation) ---
RUN git clone --depth 1 --branch base-1_32_0 \
      https://github.com/gnustep/libs-base.git && \
    cd libs-base && \
    . $GNUSTEP_PREFIX/share/GNUstep/Makefiles/GNUstep.sh && \
    CC=clang CXX=clang++ ./configure \
      --prefix=$GNUSTEP_PREFIX \
      --with-library-combo=ng-gnu-gnu \
      --with-runtime-abi=gnustep-2.2 && \
    make -j4 && \
    make install
RUN ldconfig

ENV LD_LIBRARY_PATH=/opt/gnustep/lib

WORKDIR /app

COPY vendor ./vendor
COPY src ./src

# Compile C sources and Objective-C sources using GNUstep Foundation
RUN set -ex; \
    OBJC_FLAGS="$(gnustep-config --objc-flags)"; \
    BASE_LIBS="$(gnustep-config --base-libs)"; \
    clang -O2 -c vendor/mongoose/mongoose.c -o mongoose.o; \
    clang -O2 -c src/ISO8583/iso8583_parser.c -o iso8583_parser.o; \
    clang -O2 -fobjc-arc -fblocks -fobjc-runtime=gnustep-2.2 $OBJC_FLAGS \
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
      -L$GNUSTEP_PREFIX/lib -Wl,-rpath,$GNUSTEP_PREFIX/lib \
      -ldispatch -lsqlite3 -lrabbitmq -lpthread -lm \
      -o /app/iso8583-server

# --- Unit tests (docker build --target test .) ---
FROM builder AS test

COPY tests ./tests

RUN set -ex; \
    OBJC_FLAGS="$(gnustep-config --objc-flags)"; \
    BASE_LIBS="$(gnustep-config --base-libs)"; \
    LINK_FLAGS="$BASE_LIBS -L$GNUSTEP_PREFIX/lib -Wl,-rpath,$GNUSTEP_PREFIX/lib -ldispatch"; \
    clang -Wall -Wextra src/ISO8583/iso8583_parser.c tests/test_iso8583_parser.c \
      -o test_iso8583; \
    clang -Wall -Wextra -fobjc-arc -fblocks -fobjc-runtime=gnustep-2.2 $OBJC_FLAGS \
      src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Decoder.m tests/test_iso8583_decoder.m \
      $LINK_FLAGS -o test_iso8583_decoder; \
    clang -Wall -Wextra -fobjc-arc -fblocks -fobjc-runtime=gnustep-2.2 $OBJC_FLAGS \
      src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Encoder.m tests/test_iso8583_encoder.m \
      $LINK_FLAGS -o test_iso8583_encoder; \
    clang -Wall -Wextra -fobjc-arc -fblocks -fobjc-runtime=gnustep-2.2 $OBJC_FLAGS \
      src/ISO8583/iso8583_parser.c src/ISO8583/ISO8583Encoder.m src/ISO8583/ISO8583Decoder.m \
      tests/test_iso8583_roundtrip.m \
      $LINK_FLAGS -o test_iso8583_roundtrip; \
    ./test_iso8583; \
    ./test_iso8583_decoder; \
    ./test_iso8583_encoder; \
    ./test_iso8583_roundtrip

FROM ubuntu:24.04 AS runtime

ENV DEBIAN_FRONTEND=noninteractive
ENV GNUSTEP_PREFIX=/opt/gnustep
ENV LD_LIBRARY_PATH=/opt/gnustep/lib

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    libgnutls30t64 \
    libffi8 \
    libicu74 \
    libxml2 \
    libxslt1.1 \
    libssl3t64 \
    libavahi-client3 \
    zlib1g \
    libcurl4t64 \
    libcurl3-gnutls \
    libatomic1 \
    libpthread-workqueue0 \
    libblocksruntime0 \
    librabbitmq4 \
    libsqlite3-0 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /opt/gnustep /opt/gnustep
RUN ldconfig

WORKDIR /app

COPY --from=builder /app/iso8583-server /app/iso8583-server

RUN mkdir -p /app/data

ENV RABBITMQ_HOST=rabbitmq \
    RABBITMQ_PORT=5672 \
    RABBITMQ_VHOST=iso8583_vhost \
    RABBITMQ_USER=iso8583_app

EXPOSE 8085

HEALTHCHECK --interval=10s --timeout=5s --start-period=10s --retries=5 \
  CMD curl -fsS "http://localhost:${SERVER_PORT:-8085}/health" || exit 1

CMD ["/app/iso8583-server"]
