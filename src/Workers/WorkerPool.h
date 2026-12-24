#import <Foundation/Foundation.h>

@class IdempotencyManager;

NS_ASSUME_NONNULL_BEGIN

@interface WorkerPool : NSObject

- (instancetype)initWithWorkerCount:(NSInteger)workerCount;

- (instancetype)initWithWorkerCount:(NSInteger)workerCount
                 idempotencyManager:(nullable IdempotencyManager *)idempotencyManager;

- (void)start;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
