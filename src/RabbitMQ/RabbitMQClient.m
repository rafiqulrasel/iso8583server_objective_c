
#import "RabbitMQClient.h"

#if __has_include(<rabbitmq-c/amqp.h>)
#import <rabbitmq-c/amqp.h>
#import <rabbitmq-c/tcp_socket.h>
#else
#import <amqp.h>
#import <amqp_tcp_socket.h>
#endif

@interface RabbitMQClient ()

@property (nonatomic, assign) amqp_connection_state_t connection;
@property (nonatomic, assign) BOOL connected;
@property (nonatomic, assign) int channel;

@end

@implementation RabbitMQClient

- (instancetype)init {
    self = [super init];

    if (self) {
        _connection = NULL;
        _connected = NO;
        _channel = 1;
    }

    return self;
}

- (BOOL)connect {

    @synchronized (self) {

        if (self.connected) {
            return YES;
        }

        NSDictionary *environment =
            [[NSProcessInfo processInfo] environment];

        NSString *host =
            environment[@"RABBITMQ_HOST"] ?: @"127.0.0.1";

        NSString *portString =
            environment[@"RABBITMQ_PORT"] ?: @"5672";

        NSString *vhost =
            environment[@"RABBITMQ_VHOST"] ?: @"iso8583_vhost";

        NSString *username =
            environment[@"RABBITMQ_USER"] ?: @"iso8583_app";

        NSString *password =
            environment[@"RABBITMQ_PASSWORD"];

        NSString *queueName =
            environment[@"RABBITMQ_QUEUE"];
        if (queueName.length == 0) {
            queueName = @"iso8583.transactions";
        }

        if (password.length == 0) {
            NSLog(@"RabbitMQ password is not configured");
            return NO;
        }

        self.connection = amqp_new_connection();

        if (self.connection == NULL) {
            NSLog(@"Failed to create RabbitMQ connection");
            return NO;
        }

        amqp_socket_t *socket =
            amqp_tcp_socket_new(self.connection);

        if (socket == NULL) {
            NSLog(@"Failed to create RabbitMQ socket");
            [self disconnect];
            return NO;
        }

        int socketStatus = amqp_socket_open(
            socket,
            host.UTF8String,
            portString.intValue
        );

        if (socketStatus != AMQP_STATUS_OK) {
            NSLog(@"Socket error: %s",
                  amqp_error_string2(socketStatus));

            [self disconnect];
            return NO;
        }

        // Login
        amqp_rpc_reply_t loginReply = amqp_login(
            self.connection,
            vhost.UTF8String,
            0,
            131072,
            0,
            AMQP_SASL_METHOD_PLAIN,
            username.UTF8String,
            password.UTF8String
        );

        if (loginReply.reply_type != AMQP_RESPONSE_NORMAL) {
            NSLog(@"RabbitMQ login failed");
            [self disconnect];
            return NO;
        }

        // Open channel
        amqp_channel_open(self.connection, self.channel);

        amqp_rpc_reply_t channelReply =
            amqp_get_rpc_reply(self.connection);

        if (channelReply.reply_type != AMQP_RESPONSE_NORMAL) {
            NSLog(@"Channel open failed");
            [self disconnect];
            return NO;
        }

        // Declare durable queue
        amqp_queue_declare(
            self.connection,
            self.channel,
            amqp_cstring_bytes(queueName.UTF8String),
            0,
            1,
            0,
            0,
            amqp_empty_table
        );

        amqp_rpc_reply_t queueReply =
            amqp_get_rpc_reply(self.connection);

        if (queueReply.reply_type != AMQP_RESPONSE_NORMAL) {
            NSLog(@"Queue declaration failed");
            [self disconnect];
            return NO;
        }

        // Enable publisher confirms
        amqp_confirm_select(
            self.connection,
            self.channel
        );

        amqp_rpc_reply_t confirmReply =
            amqp_get_rpc_reply(self.connection);

        if (confirmReply.reply_type != AMQP_RESPONSE_NORMAL) {
            NSLog(@"Publisher confirm initialization failed");
            [self disconnect];
            return NO;
        }

        self.connected = YES;

        NSLog(@"RabbitMQ connected");
        NSLog(@"Queue: %@", queueName);
        NSLog(@"Publisher confirms: enabled");

        return YES;
    }
}

- (BOOL)publishMessage:(NSString *)message {

    @synchronized (self) {

        if (!self.connected || self.connection == NULL) {
            NSLog(@"RabbitMQ is not connected");
            return NO;
        }

        NSData *body =
            [message dataUsingEncoding:NSUTF8StringEncoding];

        if (body == nil || body.length == 0) {
            NSLog(@"Invalid or empty message");
            return NO;
        }

        // Persistent message properties
        amqp_basic_properties_t properties = {0};

        properties._flags =
            AMQP_BASIC_CONTENT_TYPE_FLAG |
            AMQP_BASIC_DELIVERY_MODE_FLAG;

        properties.content_type =
            amqp_cstring_bytes("application/json");

        properties.delivery_mode = 2;

        NSString *queueName =
            [[NSProcessInfo processInfo] environment][@"RABBITMQ_QUEUE"];
        if (queueName.length == 0) {
            queueName = @"iso8583.transactions";
        }

        // Publish to the default exchange
        int publishStatus = amqp_basic_publish(
            self.connection,
            self.channel,
            amqp_empty_bytes,
            amqp_cstring_bytes(queueName.UTF8String),
            0,
            0,
            &properties,
                                               (amqp_bytes_t){
                                                   body.length,
                                                   (void *)body.bytes
                                               }
        );

        if (publishStatus != AMQP_STATUS_OK) {
            NSLog(@"Message publish failed: %s",
                  amqp_error_string2(publishStatus));

            self.connected = NO;
            return NO;
        }

        // Wait for publisher ACK/NACK
        amqp_frame_t frame;

        while (YES) {

            int waitStatus =
                amqp_simple_wait_frame(self.connection, &frame);

            if (waitStatus != AMQP_STATUS_OK) {
                NSLog(@"Publisher confirm wait failed: %s",
                      amqp_error_string2(waitStatus));

                self.connected = NO;
                return NO;
            }

            if (frame.frame_type != AMQP_FRAME_METHOD) {
                continue;
            }

            if (frame.payload.method.id == AMQP_BASIC_ACK_METHOD) {
                NSLog(@"RabbitMQ publisher ACK received");
                return YES;
            }

            if (frame.payload.method.id == AMQP_BASIC_NACK_METHOD) {
                NSLog(@"RabbitMQ publisher NACK received");
                return NO;
            }
        }
    }
}

- (BOOL)isConnected {
    return self.connected;
}

- (void)disconnect {

    @synchronized (self) {

        if (self.connection == NULL) {
            return;
        }

        if (self.connected) {

            amqp_channel_close(
                self.connection,
                self.channel,
                AMQP_REPLY_SUCCESS
            );

            amqp_connection_close(
                self.connection,
                AMQP_REPLY_SUCCESS
            );
        }

        amqp_destroy_connection(self.connection);

        self.connection = NULL;
        self.connected = NO;

        NSLog(@"RabbitMQ disconnected");
    }
}

- (void)dealloc {
    [self disconnect];
}

@end
