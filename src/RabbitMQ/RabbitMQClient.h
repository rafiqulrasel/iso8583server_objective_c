
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RabbitMQClient : NSObject

- (BOOL)connect;

- (void)disconnect;

- (BOOL)isConnected;

- (BOOL)publishMessage:(NSString *)message;

@end

NS_ASSUME_NONNULL_END
