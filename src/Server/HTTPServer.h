#import <Foundation/Foundation.h>
#import "../RabbitMQ/RabbitMQClient.h"

@class IdempotencyManager;

NS_ASSUME_NONNULL_BEGIN

@interface HTTPServer : NSObject

- (instancetype)initWithRabbitMQClient:(RabbitMQClient *)rabbitMQ;

- (instancetype)initWithRabbitMQClient:(RabbitMQClient *)rabbitMQ
                    idempotencyManager:(nullable IdempotencyManager *)idempotencyManager;

- (BOOL)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
