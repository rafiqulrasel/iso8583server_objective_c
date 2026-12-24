
#import "HTTPServer.h"

#import "../../vendor/mongoose/mongoose.h"
#import "../ISO8583/ISO8583Decoder.h"
#import "../Idempotency/IdempotencyManager.h"

#import <ctype.h>
#import <signal.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

@interface HTTPServer ()

@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) struct mg_mgr *manager;

@property (nonatomic, strong)
    IdempotencyManager *idempotencyManager;

@property (nonatomic, strong)
    RabbitMQClient *rabbitMQClient;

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
    }

    return self;
}

// MARK: - Signal Handler

static void handleSignal(int signalNumber) {

    (void)signalNumber;

    serverShouldStop = 1;
}

// MARK: - JSON String Reader

static BOOL getJSONString(
    struct mg_str json,
    const char *path,
    struct mg_str *result
) {

    int tokenLength = 0;

    int tokenOffset = mg_json_get(
        json,
        path,
        &tokenLength
    );

    if (tokenOffset < 0 || tokenLength <= 0) {
        return NO;
    }

    if ((size_t)tokenOffset + (size_t)tokenLength > json.len) {
        return NO;
    }

    const char *token = json.buf + tokenOffset;

    size_t length = (size_t)tokenLength;

    if (length < 2 ||
        token[0] != '"' ||
        token[length - 1] != '"') {

        return NO;
    }

    for (size_t i = 1; i < length - 1; i++) {

        if (token[i] == '\\') {
            return NO;
        }
    }

    result->buf = (char *)(token + 1);
    result->len = length - 2;

    return YES;
}

// MARK: - Numeric Validation

static BOOL isNumericString(struct mg_str value) {

    if (value.buf == NULL || value.len == 0) {
        return NO;
    }

    for (size_t i = 0; i < value.len; i++) {

        if (!isdigit((unsigned char)value.buf[i])) {
            return NO;
        }
    }

    return YES;
}

// MARK: - Code Response Helper

static NSString *codeJSONFromStoredResponse(
    NSString *status,
    NSString *responseJSON
) {
    NSString *value = status.length > 0 ? status : @"PROCESSING";

    if (responseJSON.length > 0) {
        NSData *data = [responseJSON dataUsingEncoding:NSUTF8StringEncoding];
        if (data != nil) {
            NSDictionary *dict =
                [NSJSONSerialization JSONObjectWithData:data
                                                options:0
                                                  error:nil];
            if ([dict isKindOfClass:[NSDictionary class]]) {
                if ([dict[@"code"] isKindOfClass:[NSString class]]) {
                    value = dict[@"code"];
                } else if ([dict[@"iso8583Message"] isKindOfClass:[NSString class]]) {
                    value = dict[@"iso8583Message"];
                } else if ([dict[@"message"] isKindOfClass:[NSString class]]) {
                    value = dict[@"message"];
                }
            }
        }
    }

    NSDictionary *wrapped = @{@"code": value};
    NSData *jsonData =
        [NSJSONSerialization dataWithJSONObject:wrapped options:0 error:nil];

    if (jsonData == nil) {
        return @"{\"code\":\"ERROR\"}";
    }

    return [[NSString alloc] initWithData:jsonData
                                 encoding:NSUTF8StringEncoding]
           ?: @"{\"code\":\"ERROR\"}";
}

// MARK: - CORS Headers

#define CORS_HEADERS \
    "Access-Control-Allow-Origin: *\r\n" \
    "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n" \
    "Access-Control-Allow-Headers: Content-Type, Idempotency-Key, Authorization\r\n" \
    "Access-Control-Max-Age: 86400\r\n"

#define JSON_HEADERS "Content-Type: application/json\r\n" CORS_HEADERS
#define TEXT_HEADERS "Content-Type: text/plain\r\n" CORS_HEADERS

// MARK: - HTTP Event Handler

static void eventHandler(
    struct mg_connection *connection,
    int event,
    void *eventData
) {

    if (event != MG_EV_HTTP_MSG) {
        return;
    }

    struct mg_http_message *message =
        (struct mg_http_message *)eventData;

    HTTPServer *server =
        (__bridge HTTPServer *)connection->fn_data;

    // Handle CORS preflight requests
    if (mg_strcmp(message->method, mg_str("OPTIONS")) == 0) {
        mg_http_reply(
            connection,
            204,
            CORS_HEADERS,
            ""
        );
        return;
    }

    // GET /health

    if (mg_match(message->uri, mg_str("/health"), NULL)) {

        if (mg_strcmp(message->method, mg_str("GET")) != 0) {

            mg_http_reply(
                connection,
                405,
                JSON_HEADERS,
                "{\"error\":\"Method Not Allowed\"}\n"
            );

            return;
        }

        mg_http_reply(
            connection,
            200,
            JSON_HEADERS,
            "{"
            "\"status\":\"healthy\","
            "\"service\":\"iso8583-api\""
            "}\n"
        );

        return;
    }

    // GET /

    if (mg_match(message->uri, mg_str("/"), NULL)) {

        if (mg_strcmp(message->method, mg_str("GET")) != 0) {

            mg_http_reply(
                connection,
                405,
                JSON_HEADERS,
                "{\"error\":\"Method Not Allowed\"}\n"
            );

            return;
        }

        mg_http_reply(
            connection,
            200,
            JSON_HEADERS,
            "{"
            "\"service\":\"Objective-C ISO 8583 API\","
            "\"version\":\"1.0.0\""
            "}\n"
        );

        return;
    }

    // POST /api/v1/transaction  (ATM / Standard)
    // POST /api/v1/pos/transaction (POS Terminal)

    BOOL isPOSRequest = mg_match(
        message->uri,
        mg_str("/api/v1/pos/transaction"),
        NULL
    );

    BOOL isStandardRequest = mg_match(
        message->uri,
        mg_str("/api/v1/transaction"),
        NULL
    );

    if (isPOSRequest || isStandardRequest) {

        if (mg_strcmp(message->method, mg_str("POST")) != 0) {

            mg_http_reply(
                connection,
                405,
                JSON_HEADERS,
                "{\"error\":\"Method Not Allowed\"}\n"
            );

            return;
        }

        // Check dependencies

        if (server == nil ||
            server.idempotencyManager == nil ||
            server.rabbitMQClient == nil ||
            ![server.rabbitMQClient isConnected]) {

            mg_http_reply(
                connection,
                503,
                JSON_HEADERS,
                "{\"error\":\"Server dependency unavailable\"}\n"
            );

            return;
        }

        // Support either {"code":"<raw ISO 8583>"} (plain text reply)
        // or structured JSON {"mti":"0200","fields":{"3":...,"4":...,"11":...}}.

        struct mg_str codeStr;
        BOOL isCodeMode = getJSONString(
            message->body,
            "$.code",
            &codeStr
        );

        NSDictionary *decodedCodePayload = nil;
        NSString *rawISOCode = nil;

        if (isCodeMode) {

            rawISOCode =
                [[NSString alloc] initWithBytes:codeStr.buf
                                         length:codeStr.len
                                       encoding:NSUTF8StringEncoding];

            if (rawISOCode.length == 0) {
                mg_http_reply(
                    connection,
                    400,
                    TEXT_HEADERS,
                    "ERROR: Empty ISO 8583 code\n"
                );
                return;
            }

            ISO8583Decoder *decoder = [[ISO8583Decoder alloc] init];
            NSError *decodeError = nil;
            NSDictionary<NSString *, NSString *> *parsed =
                [decoder decodeMessage:rawISOCode error:&decodeError];

            if (parsed == nil || decodeError != nil) {
                NSString *errMsg =
                    decodeError.localizedDescription ?: @"Invalid ISO 8583 code";
                mg_http_reply(
                    connection,
                    400,
                    TEXT_HEADERS,
                    "ERROR: %s\n",
                    errMsg.UTF8String
                );
                return;
            }

            NSMutableDictionary<NSString *, NSString *> *forwardFields =
                [NSMutableDictionary dictionary];

            for (NSString *key in @[@"2", @"3", @"4", @"11", @"18", @"22", @"25", @"37", @"38", @"39", @"41", @"42", @"43", @"49", @"54", @"102"]) {
                if (parsed[key].length > 0) {
                    forwardFields[key] = parsed[key];
                }
            }

            decodedCodePayload = @{
                @"mti": parsed[@"mti"] ?: @"",
                @"fields": forwardFields
            };

        } else {

            // Read ISO fields

            struct mg_str mti;
            struct mg_str processingCode;
            struct mg_str amount;
            struct mg_str stan;

            BOOL validMTI = getJSONString(
                message->body,
                "$.mti",
                &mti
            );

            BOOL validProcessingCode = getJSONString(
                message->body,
                "$.fields.3",
                &processingCode
            );

            BOOL validAmount = getJSONString(
                message->body,
                "$.fields.4",
                &amount
            );

            BOOL validSTAN = getJSONString(
                message->body,
                "$.fields.11",
                &stan
            );

            if (!validMTI ||
                !validProcessingCode ||
                !validAmount ||
                !validSTAN) {

                mg_http_reply(
                    connection,
                    400,
                    JSON_HEADERS,
                    "{"
                    "\"status\":\"error\","
                    "\"message\":\"Required ISO 8583 fields are missing or invalid\""
                    "}\n"
                );

                return;
            }

            // Validate MTI

            if (mti.len != 4 ||
                memcmp(mti.buf, "0200", 4) != 0) {

                mg_http_reply(
                    connection,
                    400,
                    JSON_HEADERS,
                    "{\"error\":\"Invalid MTI. Expected 0200\"}\n"
                );

                return;
            }

            // Validate Processing Code

            if (processingCode.len != 6 ||
                !isNumericString(processingCode)) {

                mg_http_reply(
                    connection,
                    400,
                    JSON_HEADERS,
                    "{\"error\":\"Processing Code must contain 6 digits\"}\n"
                );

                return;
            }

            // Validate Amount

            if (amount.len != 12 ||
                !isNumericString(amount)) {

                mg_http_reply(
                    connection,
                    400,
                    JSON_HEADERS,
                    "{\"error\":\"Amount must contain 12 digits\"}\n"
                );

                return;
            }

            // Validate STAN

            if (stan.len != 6 ||
                !isNumericString(stan)) {

                mg_http_reply(
                    connection,
                    400,
                    JSON_HEADERS,
                    "{\"error\":\"STAN must contain 6 digits\"}\n"
                );

                return;
            }
        }

        // Read Idempotency-Key (auto-generate for {"code":"..."} if omitted)

        struct mg_str *keyHeader =
            mg_http_get_header(message, "Idempotency-Key");

        NSString *idempotencyKey = nil;

        if (keyHeader != NULL && keyHeader->len > 0 && keyHeader->len <= 128) {
            idempotencyKey =
                [[NSString alloc] initWithBytes:keyHeader->buf
                                         length:keyHeader->len
                                       encoding:NSUTF8StringEncoding];
        } else if (isCodeMode) {
            idempotencyKey = [[NSUUID UUID] UUIDString];
        } else {
            mg_http_reply(
                connection,
                400,
                JSON_HEADERS,
                "{\"error\":\"Valid Idempotency-Key header is required\"}\n"
            );

            return;
        }

        NSString *payloadJSON =
            [[NSString alloc] initWithBytes:message->body.buf
                                     length:message->body.len
                                   encoding:NSUTF8StringEncoding];

        if (idempotencyKey == nil ||
            payloadJSON == nil ||
            idempotencyKey.length == 0) {

            mg_http_reply(
                connection,
                400,
                JSON_HEADERS,
                "{\"error\":\"Invalid UTF-8 request\"}\n"
            );

            return;
        }

        // Production: use authenticated merchant identity

        NSDictionary<NSString *, NSString *> *procEnv =
            [[NSProcessInfo processInfo] environment];

        NSString *merchantID = nil;
        if (isPOSRequest) {
            merchantID = procEnv[@"DEFAULT_POS_MERCHANT_ID"];
            if (merchantID.length == 0) {
                merchantID = @"POS-MERCHANT";
            }
        } else {
            merchantID = procEnv[@"DEFAULT_MERCHANT_ID"];
            if (merchantID.length == 0) {
                merchantID = @"DEMO-MERCHANT";
            }
        }

        NSString *transactionType = isPOSRequest ? @"POS" : @"STANDARD";
        NSString *channel = isPOSRequest ? @"POS" : @"ATM";

        // Claim Idempotency Key

        NSString *oldStatus = nil;
        NSString *oldResponse = nil;

        IdempotencyResult result =
            [server.idempotencyManager
                claimRequestWithMerchantID:merchantID
                idempotencyKey:idempotencyKey
                payloadJSON:payloadJSON
                oldStatus:&oldStatus
                oldResponse:&oldResponse];

        // Handle Idempotency

        switch (result) {

            case IdempotencyResultNew: {

                // Use decoded {"code":"..."} payload or parse JSON body

                NSError *jsonError = nil;
                id transactionPayload = decodedCodePayload;

                if (transactionPayload == nil) {
                    NSData *payloadData =
                        [payloadJSON dataUsingEncoding:NSUTF8StringEncoding];

                    transactionPayload =
                        [NSJSONSerialization
                            JSONObjectWithData:payloadData
                            options:0
                            error:&jsonError];
                }

                if (jsonError != nil || transactionPayload == nil) {

                    [server.idempotencyManager
                        updateStatus:@"QUEUE_PUBLISH_FAILED"
                        responseJSON:nil
                        merchantID:merchantID
                        idempotencyKey:idempotencyKey];

                    mg_http_reply(
                        connection,
                        400,
                        JSON_HEADERS,
                        "{\"error\":\"Invalid transaction JSON\"}\n"
                    );

                    return;
                }

                // Generate request ID

                NSString *requestID = NSUUID.UUID.UUIDString;

                // Configurable deadline (default 15 seconds)

                NSString *timeoutEnv =
                    [[NSProcessInfo processInfo] environment][@"REQUEST_TIMEOUT_SECONDS"];
                NSTimeInterval timeoutSeconds = timeoutEnv.doubleValue > 0.0
                    ? timeoutEnv.doubleValue
                    : 15.0;

                NSDate *acceptedAt = [NSDate date];

                NSDate *expiresAt =
                    [acceptedAt dateByAddingTimeInterval:timeoutSeconds];

                NSISO8601DateFormatter *formatter =
                    [[NSISO8601DateFormatter alloc] init];

                // Create message envelope

                NSDictionary *envelope = @{
                    @"requestId": requestID,
                    @"transactionType": transactionType,
                    @"channel": channel,
                    @"merchantId": merchantID,
                    @"idempotencyKey": idempotencyKey,
                    @"acceptedAt": [formatter stringFromDate:acceptedAt],
                    @"expiresAt": [formatter stringFromDate:expiresAt],
                    @"timeoutSeconds": @(timeoutSeconds),
                    @"payload": transactionPayload
                };

                NSData *messageData =
                    [NSJSONSerialization
                        dataWithJSONObject:envelope
                        options:0
                        error:&jsonError];

                if (messageData == nil || jsonError != nil) {

                    [server.idempotencyManager
                        updateStatus:@"QUEUE_PUBLISH_FAILED"
                        responseJSON:nil
                        merchantID:merchantID
                        idempotencyKey:idempotencyKey];

                    mg_http_reply(
                        connection,
                        500,
                        JSON_HEADERS,
                        "{\"error\":\"Message serialization failed\"}\n"
                    );

                    return;
                }

                NSString *rabbitMessage =
                    [[NSString alloc] initWithData:messageData
                                          encoding:NSUTF8StringEncoding];

                // Publish to RabbitMQ

                BOOL published =
                    [server.rabbitMQClient publishMessage:rabbitMessage];

                if (!published) {

                    [server.idempotencyManager
                        updateStatus:@"QUEUE_PUBLISH_FAILED"
                        responseJSON:nil
                        merchantID:merchantID
                        idempotencyKey:idempotencyKey];

                    mg_http_reply(
                        connection,
                        503,
                        JSON_HEADERS,
                        "{"
                        "\"status\":\"QUEUE_PUBLISH_FAILED\","
                        "\"message\":\"Unable to publish transaction\""
                        "}\n"
                    );

                    return;
                }

                // Prepare response

                NSDictionary *response = @{
                    @"requestId": requestID,
                    @"transactionType": transactionType,
                    @"channel": channel,
                    @"status": @"PROCESSING",
                    @"message": isPOSRequest
                        ? @"POS transaction accepted"
                        : @"Transaction accepted"
                };

                NSData *responseData =
                    [NSJSONSerialization
                        dataWithJSONObject:response
                        options:0
                        error:nil];

                NSString *responseJSON =
                    [[NSString alloc] initWithData:responseData
                                          encoding:NSUTF8StringEncoding];

                [server.idempotencyManager
                    updateStatus:@"PROCESSING"
                    responseJSON:responseJSON
                    merchantID:merchantID
                    idempotencyKey:idempotencyKey];

                if (isCodeMode) {
                    // Wait up to 15 seconds for the worker pool to process and return {"code":"0210..."}
                    NSString *finalStatus = @"PROCESSING";
                    NSString *finalResponse = nil;

                    while ([expiresAt timeIntervalSinceNow] > 0.0) {
                        NSString *curStatus = nil;
                        NSString *curResponse = nil;
                        [server.idempotencyManager
                            claimRequestWithMerchantID:merchantID
                            idempotencyKey:idempotencyKey
                            payloadJSON:payloadJSON
                            oldStatus:&curStatus
                            oldResponse:&curResponse];

                        if ([curStatus isEqualToString:@"COMPLETED"] ||
                            [curStatus isEqualToString:@"FAILED"] ||
                            [curStatus isEqualToString:@"TIMEOUT"]) {
                            finalStatus = curStatus;
                            finalResponse = curResponse;
                            break;
                        }

                        usleep(50000); // 50ms poll interval
                    }

                    if ([finalStatus isEqualToString:@"COMPLETED"]) {
                        NSString *body =
                            codeJSONFromStoredResponse(finalStatus, finalResponse);
                        mg_http_reply(
                            connection,
                            200,
                            JSON_HEADERS,
                            "%s\n",
                            body.UTF8String
                        );
                    } else if ([finalStatus isEqualToString:@"FAILED"]) {
                        NSString *body =
                            codeJSONFromStoredResponse(finalStatus, finalResponse);
                        mg_http_reply(
                            connection,
                            500,
                            JSON_HEADERS,
                            "%s\n",
                            body.UTF8String
                        );
                    } else {
                        mg_http_reply(
                            connection,
                            504,
                            JSON_HEADERS,
                            "{\"code\":\"TIMEOUT\"}\n"
                        );
                    }
                } else {
                    mg_http_reply(
                        connection,
                        202,
                        JSON_HEADERS,
                        "%.*s\n",
                        (int)responseData.length,
                        (const char *)responseData.bytes
                    );
                }

                return;
            }

            case IdempotencyResultExisting: {

                if ([oldStatus isEqualToString:@"QUEUE_PUBLISH_FAILED"]) {

                    if (isCodeMode) {
                        mg_http_reply(
                            connection,
                            503,
                            TEXT_HEADERS,
                            "ERROR:QUEUE_PUBLISH_FAILED\n"
                        );
                    } else {
                        mg_http_reply(
                            connection,
                            503,
                            JSON_HEADERS,
                            "{\"error\":\"Previous queue publish failed\"}\n"
                        );
                    }

                    return;
                }

                if (oldResponse != nil &&
                    oldResponse.length > 0) {

                    if (isCodeMode) {
                        NSString *body =
                            codeJSONFromStoredResponse(oldStatus, oldResponse);
                        mg_http_reply(
                            connection,
                            200,
                            JSON_HEADERS,
                            "%s\n",
                            body.UTF8String
                        );
                    } else {
                        mg_http_reply(
                            connection,
                            200,
                            JSON_HEADERS,
                            "%.*s\n",
                            (int)oldResponse.length,
                            oldResponse.UTF8String
                        );
                    }

                } else {

                    const char *status =
                        oldStatus.UTF8String != NULL
                        ? oldStatus.UTF8String
                        : "PROCESSING";

                    if (isCodeMode) {
                        mg_http_reply(
                            connection,
                            202,
                            TEXT_HEADERS,
                            "%s\n",
                            status
                        );
                    } else {
                        mg_http_reply(
                            connection,
                            202,
                            JSON_HEADERS,
                            "{"
                            "\"status\":\"%s\","
                            "\"message\":\"Transaction already exists\""
                            "}\n",
                            status
                        );
                    }
                }

                return;
            }

            case IdempotencyResultConflict: {

                if (isCodeMode) {
                    mg_http_reply(
                        connection,
                        409,
                        TEXT_HEADERS,
                        "ERROR:CONFLICT:Same Idempotency-Key used with different payload\n"
                    );
                } else {
                    mg_http_reply(
                        connection,
                        409,
                        JSON_HEADERS,
                        "{"
                        "\"error\":\"Idempotency key conflict\","
                        "\"message\":\"Same key used with different payload\""
                        "}\n"
                    );
                }

                return;
            }

            case IdempotencyResultError:
            default: {

                mg_http_reply(
                    connection,
                    500,
                    JSON_HEADERS,
                    "{\"error\":\"Idempotency processing failed\"}\n"
                );

                return;
            }
        }
    }

    // 404 Not Found

    mg_http_reply(
        connection,
        404,
        JSON_HEADERS,
        "{"
        "\"status\":\"error\","
        "\"message\":\"Not Found\""
        "}\n"
    );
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

    serverShouldStop = 0;

    signal(SIGINT, handleSignal);
    signal(SIGTERM, handleSignal);

    NSLog(@"====================================");
    NSLog(@" Objective-C ISO 8583 API Server");
    NSLog(@" Listening on port %ld", (long)serverPort);
    NSLog(@" Health: http://localhost:%ld/health", (long)serverPort);
    NSLog(@" Transactions:     POST /api/v1/transaction");
    NSLog(@" POS Transactions: POST /api/v1/pos/transaction");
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
        self.running = NO;

        mg_mgr_free(manager);

        free(manager);

        NSLog(@"HTTP Server stopped");
    }
}

@end
