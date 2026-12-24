#import <Foundation/Foundation.h>

@class IdempotencyManager;

NS_ASSUME_NONNULL_BEGIN

@interface Worker : NSObject

- (instancetype)initWithWorkerID:(NSInteger)workerID;

- (instancetype)initWithWorkerID:(NSInteger)workerID
              idempotencyManager:(nullable IdempotencyManager *)idempotencyManager;

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
