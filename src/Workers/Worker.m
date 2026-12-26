#import "Worker.h"

#import "../ISO8583/ISO8583Decoder.h"
#import "../ISO8583/ISO8583Encoder.h"
#import "../Idempotency/IdempotencyManager.h"
#import "../Utilities/DeadlineManager.h"

#if __has_include(<rabbitmq-c/amqp.h>)
#import <rabbitmq-c/amqp.h>
#import <rabbitmq-c/tcp_socket.h>
#else
#import <amqp.h>
#import <amqp_tcp_socket.h>
#endif

#import <ctype.h>

@interface Worker ()

@property (nonatomic, assign) NSInteger workerID;
@property (atomic, assign) BOOL running;
@property (nonatomic, strong, nullable) IdempotencyManager *idempotencyManager;

@end

@implementation Worker

- (instancetype)initWithWorkerID:(NSInteger)workerID {
    return [self initWithWorkerID:workerID idempotencyManager:nil];
}

- (instancetype)initWithWorkerID:(NSInteger)workerID
              idempotencyManager:(nullable IdempotencyManager *)idempotencyManager {
    self = [super init];

    if (self) {
        _workerID = workerID;
        _idempotencyManager = idempotencyManager;
        _running = NO;
    }

    return self;
}

- (void)start {

    if (self.running) {
        return;
    }

    self.running = YES;

    NSLog(@"[Worker %ld] Starting...",
          (long)self.workerID);

    [NSThread detachNewThreadSelector:@selector(runWorker)
                             toTarget:self
                           withObject:nil];
}

- (void)stop {

    NSLog(@"[Worker %ld] Stopping...",
          (long)self.workerID);

    self.running = NO;
}

- (void)updateIdempotencyStatus:(NSString *)status
                   responseJSON:(NSString *)responseJSON
                     merchantID:(nullable NSString *)merchantID
                 idempotencyKey:(nullable NSString *)idempotencyKey {

    if (self.idempotencyManager == nil ||
        merchantID.length == 0 ||
        idempotencyKey.length == 0) {
        return;
    }

    BOOL updated = [self.idempotencyManager updateStatus:status
                                            responseJSON:responseJSON
                                              merchantID:merchantID
                                          idempotencyKey:idempotencyKey];

    if (!updated) {
        NSLog(@"[Worker %ld] Failed to update idempotency record (%@/%@) to %@",
              (long)self.workerID,
              merchantID,
              idempotencyKey,
              status);
    }
}

- (void)processEnvelope:(NSDictionary *)message {

    NSString *requestID = message[@"requestId"] ?: @"UNKNOWN";
    NSString *merchantID = message[@"merchantId"];
    NSString *idempotencyKey = message[@"idempotencyKey"];
    NSString *expiresAt = message[@"expiresAt"];
    NSDictionary *payload = message[@"payload"];

    // 1. Strict 15-second deadline check BEFORE processing.
    if ([DeadlineManager isExpired:expiresAt]) {

        NSLog(@"[Worker %ld] Request expired before processing (cancelled): %@",
              (long)self.workerID,
              requestID);

        NSString *timeoutJSON =
            [DeadlineManager timeoutResponseJSONForRequestID:requestID];

        [self updateIdempotencyStatus:@"TIMEOUT"
                         responseJSON:timeoutJSON
                           merchantID:merchantID
                       idempotencyKey:idempotencyKey];
        return;
    }

    if (![payload isKindOfClass:[NSDictionary class]]) {

        NSLog(@"[Worker %ld] Missing or invalid payload for request: %@",
              (long)self.workerID,
              requestID);

        NSString *failedJSON =
            [DeadlineManager failedResponseJSONForRequestID:requestID
                                                  errorCode:@"30"
                                                    message:@"Invalid ISO 8583 transaction payload"];

        [self updateIdempotencyStatus:@"FAILED"
                         responseJSON:failedJSON
                           merchantID:merchantID
                       idempotencyKey:idempotencyKey];
        return;
    }

    // 2. Resolve ISO 8583 wire format. The WebSocket endpoint sends
    //    {"code":"0200..."}; structured {"mti":...,"fields":{...}} payloads
    //    are still accepted and encoded here.
    ISO8583Encoder *encoder = [[ISO8583Encoder alloc] init];
    NSError *error = nil;

    NSString *rawISO = nil;

    id codePayload = payload[@"code"];

    if ([codePayload isKindOfClass:[NSString class]] &&
        [(NSString *)codePayload length] > 0) {
        rawISO = (NSString *)codePayload;
    } else {
        rawISO = [encoder encodeMessage:payload error:&error];
    }

    if (rawISO == nil || error != nil) {

        NSLog(@"[Worker %ld] ISO 8583 encode failed for %@: %@",
              (long)self.workerID,
              requestID,
              error.localizedDescription);

        NSString *failedJSON =
            [DeadlineManager failedResponseJSONForRequestID:requestID
                                                  errorCode:@"30"
                                                    message:error.localizedDescription ?: @"ISO 8583 encoding failed"];

        [self updateIdempotencyStatus:@"FAILED"
                         responseJSON:failedJSON
                           merchantID:merchantID
                       idempotencyKey:idempotencyKey];
        return;
    }

    // 3. Parse/validate ISO 8583 wire format using C parser via ISO8583Decoder.
    ISO8583Decoder *decoder = [[ISO8583Decoder alloc] init];
    NSDictionary<NSString *, NSString *> *parsed =
        [decoder decodeMessage:rawISO error:&error];

    if (parsed == nil || error != nil) {

        NSLog(@"[Worker %ld] ISO 8583 parse failed for %@: %@",
              (long)self.workerID,
              requestID,
              error.localizedDescription);

        NSString *failedJSON =
            [DeadlineManager failedResponseJSONForRequestID:requestID
                                                  errorCode:@"30"
                                                    message:error.localizedDescription ?: @"ISO 8583 parsing failed"];

        [self updateIdempotencyStatus:@"FAILED"
                         responseJSON:failedJSON
                           merchantID:merchantID
                       idempotencyKey:idempotencyKey];
        return;
    }

    // 4. Build 0210 ISO 8583 financial response message based on transaction type.
    NSString *transactionType =
        [message[@"transactionType"] isKindOfClass:[NSString class]]
            ? [message[@"transactionType"] uppercaseString]
            : @"STANDARD";

    BOOL isPOS = [transactionType isEqualToString:@"POS"];

    // Echo every parsed data element (DE2..DE128) into the 0210 response,
    // then apply the response-specific fields below.
    NSMutableDictionary<NSString *, NSString *> *responseFields =
        [NSMutableDictionary dictionary];

    for (NSString *key in parsed) {

        if (![key isKindOfClass:[NSString class]] || key.length == 0) {
            continue;
        }

        // Skip metadata keys and the bitmap itself (bitmaps are regenerated).
        if (!isdigit((unsigned char)key.UTF8String[0])) {
            continue;
        }

        int fieldNumber = key.intValue;
        if (fieldNumber < 2 || fieldNumber > 128) {
            continue;
        }

        // Never echo the PIN block back in a response.
        if (fieldNumber == 52) {
            continue;
        }

        NSString *value = parsed[key];
        if ([value isKindOfClass:[NSString class]] && value.length > 0) {
            responseFields[key] = value;
        }
    }

    NSString *stan = parsed[@"11"] ?: @"000000";
    NSString *rrn = nil;
    NSString *authCode = nil;

    if (isPOS) {
        // POS-specific response formatting (purchase/merchant terminal flow)
        rrn = [NSString stringWithFormat:@"000004%@", stan];
        authCode = @"P01250";
        responseFields[@"37"] = rrn;
        responseFields[@"38"] = authCode;
        responseFields[@"39"] = @"00";
        if (responseFields[@"41"].length == 0) {
            responseFields[@"41"] = @"POS00001";
        }
        // POS purchase responses omit ATM balance field (DE54).
        [responseFields removeObjectForKey:@"54"];
        NSLog(@"[Worker %ld] Handling POS transaction %@ (TID=%@, STAN=%@, DE4=%@)",
              (long)self.workerID,
              requestID,
              responseFields[@"41"],
              stan,
              parsed[@"4"] ?: @"");
    } else {
        // Standard / ATM response formatting
        rrn = [NSString stringWithFormat:@"000003%@", stan];
        authCode = @"A01250";
        responseFields[@"37"] = rrn;
        responseFields[@"38"] = authCode;
        responseFields[@"39"] = @"00";
        responseFields[@"54"] = @"1002050C000004850000";
    }

    // 0100 authorisation requests receive 0110; 0200 financial requests 0210.
    NSString *requestMTI = parsed[@"mti"] ?: @"0200";
    NSString *responseMTI = [requestMTI isEqualToString:@"0100"]
        ? @"0110"
        : @"0210";

    NSDictionary *responsePayload = @{
        @"mti": responseMTI,
        @"fields": responseFields
    };

    NSString *responseISO = [encoder encodeMessage:responsePayload error:&error];

    if (responseISO == nil || error != nil) {
        NSLog(@"[Worker %ld] ISO 8583 response encode failed for %@: %@",
              (long)self.workerID,
              requestID,
              error.localizedDescription);

        NSString *failedJSON =
            [DeadlineManager failedResponseJSONForRequestID:requestID
                                                  errorCode:@"96"
                                                    message:error.localizedDescription ?: @"ISO 8583 response encoding failed"];

        [self updateIdempotencyStatus:@"FAILED"
                         responseJSON:failedJSON
                           merchantID:merchantID
                       idempotencyKey:idempotencyKey];
        return;
    }

    // 5. Strict 15-second deadline check AFTER processing before committing COMPLETED.
    if ([DeadlineManager isExpired:expiresAt]) {

        NSLog(@"[Worker %ld] Request expired during processing (cancelled): %@",
              (long)self.workerID,
              requestID);

        NSString *timeoutJSON =
            [DeadlineManager timeoutResponseJSONForRequestID:requestID];

        [self updateIdempotencyStatus:@"TIMEOUT"
                         responseJSON:timeoutJSON
                           merchantID:merchantID
                       idempotencyKey:idempotencyKey];
        return;
    }

    // 6. Build COMPLETED response and persist to SQLite idempotency store.
    NSDictionary *responseDict = @{
        @"requestId": requestID,
        @"transactionType": isPOS ? @"POS" : @"STANDARD",
        @"channel": isPOS ? @"POS" : @"ATM",
        @"status": @"COMPLETED",
        @"responseCode": @"00",
        @"authCode": authCode,
        @"rrn": rrn,
        @"code": responseISO,
        @"iso8583Message": responseISO,
        @"parsed": parsed,
        @"workerId": @(self.workerID)
    };

    NSData *responseData = [NSJSONSerialization dataWithJSONObject:responseDict
                                                           options:0
                                                             error:nil];

    NSString *responseJSON = responseData != nil
        ? [[NSString alloc] initWithData:responseData encoding:NSUTF8StringEncoding]
        : @"{\"status\":\"COMPLETED\",\"responseCode\":\"00\"}";

    [self updateIdempotencyStatus:@"COMPLETED"
                     responseJSON:responseJSON
                       merchantID:merchantID
                   idempotencyKey:idempotencyKey];

    NSLog(@"[Worker %ld] Completed request %@ (STAN=%@, DE4=%@)",
          (long)self.workerID,
          requestID,
          parsed[@"11"] ?: @"",
          parsed[@"4"] ?: @"");
}

- (void)runWorker {

    @autoreleasepool {

        NSString *host =
            [NSString stringWithUTF8String:
             getenv("RABBITMQ_HOST") ?: "127.0.0.1"];

        NSString *vhost =
            [NSString stringWithUTF8String:
             getenv("RABBITMQ_VHOST") ?: "iso8583_vhost"];

        NSString *username =
            [NSString stringWithUTF8String:
             getenv("RABBITMQ_USER") ?: "iso8583_app"];

        NSString *password =
            [NSString stringWithUTF8String:
             getenv("RABBITMQ_PASSWORD") ?: ""];

        NSString *queueName =
            [NSString stringWithUTF8String:
             getenv("RABBITMQ_QUEUE") ?: "iso8583.transactions"];

        int port = 5672;

        const char *portEnv = getenv("RABBITMQ_PORT");

        if (portEnv != NULL) {
            port = atoi(portEnv);
        }

        if (password.length == 0) {
            NSLog(@"[Worker %ld] RabbitMQ password missing",
                  (long)self.workerID);
            self.running = NO;
            return;
        }

        // Each worker owns its own connection.
        amqp_connection_state_t connection =
            amqp_new_connection();

        if (connection == NULL) {
            NSLog(@"[Worker %ld] Connection allocation failed",
                  (long)self.workerID);
            self.running = NO;
            return;
        }

        amqp_socket_t *socket =
            amqp_tcp_socket_new(connection);

        if (socket == NULL) {
            NSLog(@"[Worker %ld] Socket creation failed",
                  (long)self.workerID);

            amqp_destroy_connection(connection);
            self.running = NO;
            return;
        }

        int status = amqp_socket_open(
            socket,
            host.UTF8String,
            port
        );

        if (status != AMQP_STATUS_OK) {
            NSLog(@"[Worker %ld] RabbitMQ connection failed: %d",
                  (long)self.workerID,
                  status);

            amqp_destroy_connection(connection);
            self.running = NO;
            return;
        }

        amqp_rpc_reply_t loginReply = amqp_login(
            connection,
            vhost.UTF8String,
            0,
            131072,
            0,
            AMQP_SASL_METHOD_PLAIN,
            username.UTF8String,
            password.UTF8String
        );

        if (loginReply.reply_type != AMQP_RESPONSE_NORMAL) {

            NSLog(@"[Worker %ld] RabbitMQ login failed",
                  (long)self.workerID);

            amqp_destroy_connection(connection);
            self.running = NO;
            return;
        }

        amqp_channel_open(connection, 1);

        amqp_rpc_reply_t channelReply =
            amqp_get_rpc_reply(connection);

        if (channelReply.reply_type != AMQP_RESPONSE_NORMAL) {

            NSLog(@"[Worker %ld] Channel opening failed",
                  (long)self.workerID);

            amqp_connection_close(connection,
                                  AMQP_REPLY_SUCCESS);

            amqp_destroy_connection(connection);
            self.running = NO;
            return;
        }

        // Manual acknowledgement with prefetch count = 1.
        amqp_basic_qos(
            connection,
            1,
            0,
            1,
            0
        );

        amqp_get_rpc_reply(connection);

        amqp_basic_consume(
            connection,
            1,
            amqp_cstring_bytes(queueName.UTF8String),
            amqp_empty_bytes,
            0,
            0,
            0,
            amqp_empty_table
        );

        amqp_rpc_reply_t consumeReply =
            amqp_get_rpc_reply(connection);

        if (consumeReply.reply_type != AMQP_RESPONSE_NORMAL) {

            NSLog(@"[Worker %ld] Queue consume failed",
                  (long)self.workerID);

            amqp_channel_close(connection, 1,
                               AMQP_REPLY_SUCCESS);

            amqp_connection_close(connection,
                                  AMQP_REPLY_SUCCESS);

            amqp_destroy_connection(connection);
            self.running = NO;
            return;
        }

        NSLog(@"[Worker %ld] Listening to RabbitMQ queue...",
              (long)self.workerID);

        while (self.running) {

            amqp_envelope_t envelope;

            struct timeval timeout;
            timeout.tv_sec = 1;
            timeout.tv_usec = 0;

            amqp_rpc_reply_t result =
                amqp_consume_message(
                    connection,
                    &envelope,
                    &timeout,
                    0
                );

            if (result.reply_type == AMQP_RESPONSE_LIBRARY_EXCEPTION) {

                if (result.library_error == AMQP_STATUS_TIMEOUT) {
                    continue;
                }

                NSLog(@"[Worker %ld] RabbitMQ consume error: %d",
                      (long)self.workerID,
                      result.library_error);

                break;
            }

            if (result.reply_type != AMQP_RESPONSE_NORMAL) {
                NSLog(@"[Worker %ld] Unexpected RabbitMQ response",
                      (long)self.workerID);
                break;
            }

            @autoreleasepool {

                NSData *messageData =
                    [NSData dataWithBytes:envelope.message.body.bytes
                                   length:envelope.message.body.len];

                NSError *jsonError = nil;

                NSDictionary *message =
                    [NSJSONSerialization
                     JSONObjectWithData:messageData
                     options:0
                     error:&jsonError];

                if (![message isKindOfClass:[NSDictionary class]]) {

                    NSLog(@"[Worker %ld] Invalid message JSON",
                          (long)self.workerID);

                    // Invalid message: ACK to avoid endless redelivery.
                    amqp_basic_ack(
                        connection,
                        1,
                        envelope.delivery_tag,
                        0
                    );

                    amqp_destroy_envelope(&envelope);
                    continue;
                }

                NSString *requestID =
                    message[@"requestId"] ?: @"UNKNOWN";

                NSLog(@"[Worker %ld] Received request: %@",
                      (long)self.workerID,
                      requestID);

                [self processEnvelope:message];

                amqp_basic_ack(
                    connection,
                    1,
                    envelope.delivery_tag,
                    0
                );

                amqp_destroy_envelope(&envelope);
            }
        }

        NSLog(@"[Worker %ld] Closing RabbitMQ connection",
              (long)self.workerID);

        amqp_channel_close(
            connection,
            1,
            AMQP_REPLY_SUCCESS
        );

        amqp_connection_close(
            connection,
            AMQP_REPLY_SUCCESS
        );

        amqp_destroy_connection(connection);

        self.running = NO;
    }
}

@end
