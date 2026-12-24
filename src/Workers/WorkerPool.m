#import "WorkerPool.h"
#import "Worker.h"
#import "../Idempotency/IdempotencyManager.h"

@interface WorkerPool ()

@property (nonatomic, assign) NSInteger workerCount;
@property (nonatomic, strong, nullable) IdempotencyManager *idempotencyManager;

@property (nonatomic, strong)
NSMutableArray<Worker *> *workers;

@property (nonatomic, assign) BOOL running;

@end

@implementation WorkerPool

- (instancetype)initWithWorkerCount:(NSInteger)workerCount {
    return [self initWithWorkerCount:workerCount idempotencyManager:nil];
}

- (instancetype)initWithWorkerCount:(NSInteger)workerCount
                 idempotencyManager:(nullable IdempotencyManager *)idempotencyManager {

    self = [super init];

    if (self) {

        _workerCount = MAX(1, workerCount);
        _idempotencyManager = idempotencyManager;

        _workers = [NSMutableArray array];

        _running = NO;
    }

    return self;
}

- (void)start {

    if (self.running) {
        NSLog(@"Worker Pool is already running");
        return;
    }

    self.running = YES;

    NSLog(@"================================");
    NSLog(@"Starting Worker Pool");
    NSLog(@"Total Workers: %ld", (long)self.workerCount);
    NSLog(@"================================");

    for (NSInteger i = 1; i <= self.workerCount; i++) {

        Worker *worker =
            [[Worker alloc] initWithWorkerID:i
                          idempotencyManager:self.idempotencyManager];

        [self.workers addObject:worker];

        [worker start];

        NSLog(@"Worker %ld started", (long)i);
    }

    NSLog(@"All workers initialized successfully");
}

- (void)stop {

    if (!self.running) {
        return;
    }

    NSLog(@"Stopping Worker Pool...");

    for (Worker *worker in self.workers) {
        [worker stop];
    }

    [self.workers removeAllObjects];

    self.running = NO;

    NSLog(@"Worker Pool stopped");
}

@end
