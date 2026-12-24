
#import "HTTPServer.h"

#import "../../vendor/mongoose/mongoose.h"
#import "../ISO8583/ISO8583Decoder.h"
#import "../Idempotency/IdempotencyManager.h"
#import "../Utilities/DeadlineManager.h"

#import <ctype.h>
#import <signal.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

/*
 * The server exposes a single transaction endpoint over WebSocket:
 *
 *   ws://<host>:<port>/ws/transaction
 *
 * Client sends:   {"code":"0200..."}   (optional: "idempotencyKey", "merchantId", "transactionType")
 * Client receives: {"code":"0210..."}  (or {"code":"ERROR: <reason>"} on failure)
 *
 * Only GET /health and GET / remain as plain HTTP (for probes).
 */

@interface PendingTransaction : NSObject

@property (nonatomic, assign) unsigned long connectionID;
@property (nonatomic, copy) NSString *merchantID;
@property (nonatomic, copy) NSString *idempotencyKey;
@property (nonatomic, strong) NSDate *expiresAt;

@end

@implementation PendingTransaction
@end

@interface HTTPServer ()

@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) struct mg_mgr *manager;
@property (nonatomic, assign) struct mg_timer *pendingTimer;

@property (nonatomic, strong)
    IdempotencyManager *idempotencyManager;

@property (nonatomic, strong)
    RabbitMQClient *rabbitMQClient;

@property (nonatomic, strong)
    NSMutableDictionary<NSNumber *, NSMutableArray<PendingTransaction *> *> *pendingTransactions;

@end

@implementation HTTPServer

static volatile sig_atomic_t serverShouldStop = 0;

// MARK: - Initializer

- (instancetype)initWithRabbitMQClient:(RabbitMQClient *)rabbitMQ {
    return [self initWithRabbitMQClient:rabbitMQ idempotencyManager:nil];
}

- (instancetype)initWithRabbitMQClient:(RabbitMQClient *)rabbitMQ
                    idempotencyManager:(IdempotencyManager *)idempotencyManager {

    self = [super init];

    if (self) {
        _rabbitMQClient = rabbitMQ;
        _idempotencyManager = idempotencyManager;
        _pendingTransactions = [NSMutableDictionary dictionary];
    }

    return self;
}

// MARK: - Signal Handler

static void handleSignal(int signalNumber) {

    (void)signalNumber;

    serverShouldStop = 1;
}

// MARK: - JSON Helpers

/*
 * Reads a JSON string at path and returns it as a Foundation string.
 * Uses Mongoose's unescaping reader, so escaped characters are decoded.
 */
static NSString *jsonString(struct mg_str json, const char *path) {

    char *value = mg_json_get_str(json, path);

    if (value == NULL) {
        return nil;
    }

    NSString *result = [NSString stringWithUTF8String:value];

    mg_free(value);

    return result;
}

// MARK: - Response Helpers

static NSString *codeJSONString(NSString *code) {

    NSDictionary *wrapped = @{@"code": code.length > 0 ? code : @"ERROR"};

    NSData *jsonData =
        [NSJSONSerialization dataWithJSONObject:wrapped options:0 error:nil];

    if (jsonData == nil) {
        return @"{\"code\":\"ERROR\"}";
    }

    return [[NSString alloc] initWithData:jsonData
                                 encoding:NSUTF8StringEncoding]
           ?: @"{\"code\":\"ERROR\"}";
}

/*
 * Extracts {"code":"0210..."} from the worker's stored response JSON.
 */
static NSString *codeFromStoredResponse(NSString *responseJSON) {

    if (responseJSON.length == 0) {
        return @"ERROR: Transaction produced no response";
    }

    NSData *data = [responseJSON dataUsingEncoding:NSUTF8StringEncoding];

    if (data != nil) {
        NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data
                                                             options:0
                                                               error:nil];
        if ([dict isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in @[@"code", @"iso8583Message", @"message"]) {
                if ([dict[key] isKindOfClass:[NSString class]] &&
                    [dict[key] length] > 0) {
                    return dict[key];
                }
            }
        }
    }

    return @"ERROR: Transaction response is malformed";
}

/*
 * Maps a finished idempotency record to the {"code":...} body sent to the
 * WebSocket client. Shared by the live wait path and the replay path so a
 * replayed transaction returns the same body as the original response.
 */
static BOOL isTerminalStatus(NSString *status) {

    return [status isEqualToString:@"COMPLETED"] ||
           [status isEqualToString:@"FAILED"] ||
           [status isEqualToString:@"TIMEOUT"] ||
           [status isEqualToString:@"QUEUE_PUBLISH_FAILED"];
}

static NSString *storedErrorMessage(NSString *responseJSON) {

    if (responseJSON.length == 0) {
        return nil;
    }

    NSData *data = [responseJSON dataUsingEncoding:NSUTF8StringEncoding];

    if (data == nil) {
        return nil;
    }

    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data
                                                         options:0
                                                           error:nil];

    if ([dict isKindOfClass:[NSDictionary class]] &&
        [dict[@"message"] isKindOfClass:[NSString class]] &&
        [dict[@"message"] length] > 0) {
        return dict[@"message"];
    }

    return nil;
}

static NSString *responseBodyForStatus(NSString *status, NSString *responseJSON) {

    if ([status isEqualToString:@"COMPLETED"]) {
        return codeFromStoredResponse(responseJSON);
    }

    if ([status isEqualToString:@"TIMEOUT"]) {
        return @"TIMEOUT";
    }

    if ([status isEqualToString:@"QUEUE_PUBLISH_FAILED"]) {
        return @"ERROR: Unable to queue transaction";
    }

    // FAILED: surface the stored failure message when present.
    NSString *message = storedErrorMessage(responseJSON)
        ?: codeFromStoredResponse(responseJSON);

    if ([message hasPrefix:@"ERROR:"]) {
        return message;
    }

    return [NSString stringWithFormat:@"ERROR: %@", message];
}

// MARK: - Pending Transaction Lookup

static struct mg_connection *connectionWithID(
    struct mg_mgr *manager,
    unsigned long connectionID
) {

    if (manager == NULL) {
        return NULL;
    }

    for (struct mg_connection *c = manager->conns; c != NULL; c = c->next) {
        if (c->id == connectionID) {
            return c;
        }
    }

    return NULL;
}

// MARK: - Deterministic Idempotency Key

/*
 * FNV-1a hash so a replayed raw message maps to the same idempotency key
 * even when the client does not supply one.
 */
static NSString *derivedIdempotencyKey(NSString *code) {

    uint64_t hash = 1469598103934665603ULL;

    NSData *utf8 = [code dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *bytes = (const uint8_t *) utf8.bytes;
    size_t length = utf8.length;

    for (size_t i = 0; i < length; i++) {
        hash ^= bytes[i];
        hash *= 1099511628211ULL;
    }

    return [NSString stringWithFormat:@"ws-%016llX", (unsigned long long) hash];
}

// MARK: - Pending Response Timer

static void pendingTimerCallback(void *argument) {

    HTTPServer *server = (__bridge HTTPServer *) argument;

    [server flushPendingTransactions];
}

- (void)flushPendingTransactions {

    if (self.pendingTransactions.count == 0 || self.manager == NULL) {
        return;
    }

    NSMutableArray<NSNumber *> *finishedConnections = [NSMutableArray array];

    for (NSNumber *connectionID in self.pendingTransactions) {

        NSMutableArray<PendingTransaction *> *pendingList =
            self.pendingTransactions[connectionID];

        struct mg_connection *connection =
            connectionWithID(self.manager, connectionID.unsignedLongValue);

        if (connection == NULL || !connection->is_websocket) {
            [finishedConnections addObject:connectionID];
            continue;
        }

        NSMutableArray<PendingTransaction *> *finishedPending =
            [NSMutableArray array];

        for (PendingTransaction *pending in pendingList) {

            NSString *status = nil;
            NSString *storedResponse = nil;

            BOOL found = [self.idempotencyManager
                          fetchRecordWithMerchantID:pending.merchantID
                                     idempotencyKey:pending.idempotencyKey
                                             status:&status
                                       responseJSON:&storedResponse];

            if (found && isTerminalStatus(status)) {

                NSString *body = responseBodyForStatus(status, storedResponse);

                mg_ws_printf(connection,
                             WEBSOCKET_OP_TEXT,
                             "%s",
                             codeJSONString(body).UTF8String);

                [finishedPending addObject:pending];
                continue;
            }

            if ([pending.expiresAt timeIntervalSinceNow] <= 0.0) {

                [self.idempotencyManager updateStatus:@"TIMEOUT"
                                        responseJSON:nil
                                          merchantID:pending.merchantID
                                      idempotencyKey:pending.idempotencyKey];

                mg_ws_printf(connection,
                             WEBSOCKET_OP_TEXT,
                             "%s",
                             codeJSONString(@"TIMEOUT").UTF8String);

                [finishedPending addObject:pending];
            }
        }

        if (finishedPending.count > 0) {
            [pendingList removeObjectsInArray:finishedPending];
        }

        if (pendingList.count == 0) {
            [finishedConnections addObject:connectionID];
        }
    }

    [self.pendingTransactions removeObjectsForKeys:finishedConnections];
}

// MARK: - WebSocket Transaction Handling

- (void)handleWebSocketMessage:(struct mg_ws_message *)message
                    connection:(struct mg_connection *)connection {

    struct mg_str body = message->data;

    NSString *code = jsonString(body, "$.code");

    if (code.length == 0) {
        mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                     codeJSONString(@"ERROR: Expected {\"code\":\"<ISO 8583 message>\"}").UTF8String);
        return;
    }

    // 1. Validate the ISO 8583 message before it enters the queue.
    ISO8583Decoder *decoder = [[ISO8583Decoder alloc] init];
    NSError *decodeError = nil;

    NSDictionary<NSString *, NSString *> *parsed =
        [decoder decodeMessage:code error:&decodeError];

    if (parsed == nil) {
        NSString *reason = decodeError.localizedDescription
            ?: @"Invalid ISO 8583 message";

        NSString *codeBody = [NSString stringWithFormat:@"ERROR: %@", reason];

        mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                     codeJSONString(codeBody).UTF8String);
        return;
    }

    NSString *mti = parsed[@"mti"] ?: @"";

    if (!([mti isEqualToString:@"0200"] || [mti isEqualToString:@"0100"])) {
        mg_ws_printf(connection,
                     WEBSOCKET_OP_TEXT,
                     "%s",
                     codeJSONString(@"ERROR: Unsupported MTI. Expected 0200 or 0100").UTF8String);
        return;
    }

    if (![self.rabbitMQClient isConnected]) {
        mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                     codeJSONString(@"ERROR: Queue unavailable").UTF8String);
        return;
    }

    NSDictionary<NSString *, NSString *> *env =
        [[NSProcessInfo processInfo] environment];

    // 2. Resolve transaction metadata from the client payload or environment.
    NSString *requestedType = jsonString(body, "$.transactionType");
    BOOL isPOS = [requestedType.uppercaseString isEqualToString:@"POS"];

    NSString *merchantID = jsonString(body, "$.merchantId");

    if (merchantID.length == 0) {
        merchantID = isPOS
            ? (env[@"DEFAULT_POS_MERCHANT_ID"].length > 0
                ? env[@"DEFAULT_POS_MERCHANT_ID"]
                : @"POS-MERCHANT")
            : (env[@"DEFAULT_MERCHANT_ID"].length > 0
                ? env[@"DEFAULT_MERCHANT_ID"]
                : @"DEMO-MERCHANT");
    }

    NSString *idempotencyKey = jsonString(body, "$.idempotencyKey");

    if (idempotencyKey.length == 0 || idempotencyKey.length > 128) {
        idempotencyKey = derivedIdempotencyKey(code);
    }

    NSString *transactionType = isPOS ? @"POS" : @"STANDARD";
    NSString *channel = isPOS ? @"POS" : @"ATM";

    // 3. Claim the idempotency key. The stored payload is the raw code so
    //    identical replays are recognised, different bodies conflict.
    NSString *oldStatus = nil;
    NSString *oldResponse = nil;

    IdempotencyResult claim = [self.idempotencyManager
                               claimRequestWithMerchantID:merchantID
                               idempotencyKey:idempotencyKey
                               payloadJSON:code
                               oldStatus:&oldStatus
                               oldResponse:&oldResponse];

    switch (claim) {

        case IdempotencyResultConflict:
            mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                         codeJSONString(@"ERROR: Idempotency key conflict").UTF8String);
            return;

        case IdempotencyResultError:
            mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                         codeJSONString(@"ERROR: Idempotency store unavailable").UTF8String);
            return;

        case IdempotencyResultExisting: {

            if (isTerminalStatus(oldStatus)) {
                NSString *body = responseBodyForStatus(oldStatus, oldResponse);
                mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                             codeJSONString(body).UTF8String);
                return;
            }

            // Still processing: track it and wait for the worker.
            [self trackConnection:connection
                       merchantID:merchantID
                   idempotencyKey:idempotencyKey
                 timeoutSeconds:[DeadlineManager defaultTimeoutSeconds]];

            return;
        }

        case IdempotencyResultNew:
        default:
            break;
    }

    // 4. Publish the transaction envelope to RabbitMQ.
    NSTimeInterval timeoutSeconds = [DeadlineManager defaultTimeoutSeconds];

    NSDate *acceptedAt = [NSDate date];
    NSDate *expiresAt = [acceptedAt dateByAddingTimeInterval:timeoutSeconds];

    NSString *requestID = NSUUID.UUID.UUIDString;

    NSString *accepted = [DeadlineManager iso8601StringFromDate:acceptedAt];
    NSString *expires = [DeadlineManager iso8601StringFromDate:expiresAt];

    NSDictionary *envelope = @{
        @"requestId": requestID,
        @"transactionType": transactionType,
        @"channel": channel,
        @"merchantId": merchantID,
        @"idempotencyKey": idempotencyKey,
        @"acceptedAt": accepted,
        @"expiresAt": expires,
        @"timeoutSeconds": @(timeoutSeconds),
        @"payload": @{@"code": code}
    };

    NSError *jsonError = nil;

    NSData *envelopeData =
        [NSJSONSerialization dataWithJSONObject:envelope
                                        options:0
                                          error:&jsonError];

    NSString *envelopeJSON = envelopeData != nil
        ? [[NSString alloc] initWithData:envelopeData
                                 encoding:NSUTF8StringEncoding]
        : nil;

    if (envelopeJSON.length == 0 || jsonError != nil) {

        [self.idempotencyManager updateStatus:@"QUEUE_PUBLISH_FAILED"
                                responseJSON:nil
                                  merchantID:merchantID
                              idempotencyKey:idempotencyKey];

        mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                     codeJSONString(@"ERROR: Message serialization failed").UTF8String);
        return;
    }

    // Store PROCESSING before publishing so replays see a live record.
    NSString *processingJSON = codeJSONString(@"PROCESSING");

    [self.idempotencyManager updateStatus:@"PROCESSING"
                            responseJSON:processingJSON
                              merchantID:merchantID
                          idempotencyKey:idempotencyKey];

    if (![self.rabbitMQClient publishMessage:envelopeJSON]) {

        [self.idempotencyManager updateStatus:@"QUEUE_PUBLISH_FAILED"
                                responseJSON:nil
                                  merchantID:merchantID
                              idempotencyKey:idempotencyKey];

        mg_ws_printf(connection, WEBSOCKET_OP_TEXT, "%s",
                     codeJSONString(@"ERROR: Unable to queue transaction").UTF8String);
        return;
    }

    NSLog(@"[WS] Queued %@ request %@ (MTI=%@, STAN=%@)",
          transactionType,
          requestID,
          mti,
          parsed[@"11"] ?: @"");

    [self trackConnection:connection
               merchantID:merchantID
           idempotencyKey:idempotencyKey
         timeoutSeconds:timeoutSeconds];
}

- (void)trackConnection:(struct mg_connection *)connection
             merchantID:(NSString *)merchantID
         idempotencyKey:(NSString *)idempotencyKey
       timeoutSeconds:(NSTimeInterval)timeoutSeconds {

    PendingTransaction *pending = [[PendingTransaction alloc] init];

    pending.connectionID = connection->id;
    pending.merchantID = merchantID;
    pending.idempotencyKey = idempotencyKey;
    pending.expiresAt = [NSDate dateWithTimeIntervalSinceNow:timeoutSeconds];

    // A socket may have several transactions in flight; keep them all.
    NSNumber *key = @(connection->id);
    NSMutableArray<PendingTransaction *> *pendingList = self.pendingTransactions[key];

    if (pendingList == nil) {
        pendingList = [NSMutableArray array];
        self.pendingTransactions[key] = pendingList;
    }

    [pendingList addObject:pending];
}

// MARK: - CORS Headers

#define CORS_HEADERS \
    "Access-Control-Allow-Origin: *\r\n" \
    "Access-Control-Allow-Methods: GET, OPTIONS\r\n" \
    "Access-Control-Allow-Headers: Content-Type\r\n" \
    "Access-Control-Max-Age: 86400\r\n"

#define JSON_HEADERS "Content-Type: application/json\r\n" CORS_HEADERS

// MARK: - Event Handler

static void eventHandler(
    struct mg_connection *connection,
    int event,
    void *eventData
) {

    HTTPServer *server =
        (__bridge HTTPServer *)connection->fn_data;

    switch (event) {

        case MG_EV_HTTP_MSG: {

            struct mg_http_message *message =
                (struct mg_http_message *)eventData;

            // CORS preflight

            if (mg_strcmp(message->method, mg_str("OPTIONS")) == 0) {
                mg_http_reply(connection, 204, CORS_HEADERS, "");
                return;
            }

            // WebSocket transaction endpoint

            BOOL isWebSocketPath =
                mg_match(message->uri, mg_str("/ws/transaction"), NULL) ||
                mg_match(message->uri, mg_str("/ws"), NULL);

            if (isWebSocketPath) {

                if (!server.running) {
                    mg_http_reply(connection, 503, JSON_HEADERS,
                                  "{\"error\":\"Server unavailable\"}\n");
                    return;
                }

                mg_ws_upgrade(connection, message, NULL);
                return;
            }

            // GET /health

            if (mg_match(message->uri, mg_str("/health"), NULL)) {

                if (mg_strcmp(message->method, mg_str("GET")) != 0) {
                    mg_http_reply(connection, 405, JSON_HEADERS,
                                  "{\"error\":\"Method Not Allowed\"}\n");
                    return;
                }

                mg_http_reply(connection, 200, JSON_HEADERS,
                              "{"
                              "\"status\":\"healthy\","
                              "\"service\":\"iso8583-api\","
                              "\"transport\":\"websocket\","
                              "\"endpoint\":\"/ws/transaction\""
                              "}\n");
                return;
            }

            // GET /

            if (mg_match(message->uri, mg_str("/"), NULL)) {

                if (mg_strcmp(message->method, mg_str("GET")) != 0) {
                    mg_http_reply(connection, 405, JSON_HEADERS,
                                  "{\"error\":\"Method Not Allowed\"}\n");
                    return;
                }

                mg_http_reply(connection, 200, JSON_HEADERS,
                              "{"
                              "\"service\":\"Objective-C ISO 8583 API\","
                              "\"version\":\"2.0.0\","
                              "\"transport\":\"websocket\","
                              "\"endpoint\":\"/ws/transaction\","
                              "\"request\":\"{\\\"code\\\":\\\"<ISO 8583 message>\\\"}\","
                              "\"response\":\"{\\\"code\\\":\\\"<ISO 8583 message>\\\"}\""
                              "}\n");
                return;
            }

            mg_http_reply(connection, 404, JSON_HEADERS,
                          "{\"status\":\"error\",\"message\":\"Not Found\"}\n");
            return;
        }

        case MG_EV_WS_MSG: {

            struct mg_ws_message *message =
                (struct mg_ws_message *)eventData;

            if (server != nil) {
                [server handleWebSocketMessage:message
                                    connection:connection];
            }
            return;
        }

        case MG_EV_CLOSE: {

            if (server != nil) {
                [server.pendingTransactions
                    removeObjectForKey:@(connection->id)];
            }
            return;
        }

        default:
            return;
    }
}

// MARK: - Start Server

- (BOOL)start {

    // Initialize SQLite (if not injected)

    NSDictionary<NSString *, NSString *> *env =
        [[NSProcessInfo processInfo] environment];

    if (self.idempotencyManager == nil) {
        NSString *configuredDBPath = env[@"SQLITE_DB_PATH"];
        NSString *databasePath = configuredDBPath.length > 0
            ? configuredDBPath
            : [[NSFileManager defaultManager].currentDirectoryPath
                stringByAppendingPathComponent:@"data/idempotency.sqlite3"];

        self.idempotencyManager =
            [[IdempotencyManager alloc]
                initWithDatabasePath:databasePath];
    }

    if (self.idempotencyManager == nil) {

        NSLog(@"Failed to initialize Idempotency Manager");

        return NO;
    }

    // Check RabbitMQ

    if (self.rabbitMQClient == nil ||
        ![self.rabbitMQClient isConnected]) {

        NSLog(@"RabbitMQ is not connected");

        return NO;
    }

    // Initialize Mongoose

    struct mg_mgr *manager =
        malloc(sizeof(struct mg_mgr));

    if (manager == NULL) {

        NSLog(@"Failed to allocate Mongoose manager");

        return NO;
    }

    mg_mgr_init(manager);

    NSInteger serverPort = env[@"SERVER_PORT"].integerValue;
    if (serverPort <= 0 || serverPort > 65535) {
        serverPort = 8080;
    }

    NSString *listenAddress =
        [NSString stringWithFormat:@"http://0.0.0.0:%ld", (long)serverPort];

    NSString *queueName = env[@"RABBITMQ_QUEUE"].length > 0
        ? env[@"RABBITMQ_QUEUE"]
        : @"iso8583.transactions";

    struct mg_connection *listener =
        mg_http_listen(
            manager,
            listenAddress.UTF8String,
            eventHandler,
            (__bridge void *)self
        );

    if (listener == NULL) {

        NSLog(@"Failed to start HTTP server");

        mg_mgr_free(manager);
        free(manager);

        return NO;
    }

    self.manager = manager;
    self.running = YES;

    // Poll pending WebSocket transactions every 50 ms. The timer runs while
    // the server is alive and returns immediately when nothing is pending.
    self.pendingTimer = mg_timer_add(manager,
                                     50,
                                     MG_TIMER_REPEAT,
                                     pendingTimerCallback,
                                     (__bridge void *)self);

    serverShouldStop = 0;

    signal(SIGINT, handleSignal);
    signal(SIGTERM, handleSignal);

    NSLog(@"====================================");
    NSLog(@" Objective-C ISO 8583 Server");
    NSLog(@" Listening on port %ld", (long)serverPort);
    NSLog(@" WebSocket: ws://localhost:%ld/ws/transaction", (long)serverPort);
    NSLog(@" Health:    http://localhost:%ld/health", (long)serverPort);
    NSLog(@" Idempotency: SQLite");
    NSLog(@" Queue: %@", queueName);
    NSLog(@"====================================");

    while (!serverShouldStop) {

        mg_mgr_poll(manager, 100);
    }

    [self stop];

    return YES;
}

// MARK: - Stop Server

- (void)stop {

    if (self.manager != NULL) {

        struct mg_mgr *manager = self.manager;

        self.manager = NULL;
        self.pendingTimer = NULL;
        self.running = NO;

        [self.pendingTransactions removeAllObjects];

        mg_mgr_free(manager);

        free(manager);

        NSLog(@"WebSocket Server stopped");
    }
}

@end
