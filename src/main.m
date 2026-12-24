#import <Foundation/Foundation.h>
#import <stdlib.h>

#import "Idempotency/IdempotencyManager.h"
#import "RabbitMQ/RabbitMQClient.h"
#import "Server/HTTPServer.h"
#import "Workers/WorkerPool.h"

int main(int argc, const char * argv[]) {

    @autoreleasepool {

        NSLog(@"Starting Objective-C ISO 8583 Server...");

        NSDictionary<NSString *, NSString *> *env =
            [[NSProcessInfo processInfo] environment];

        NSString *configuredDBPath = env[@"SQLITE_DB_PATH"];
        NSString *databasePath = configuredDBPath.length > 0
            ? configuredDBPath
            : [[NSFileManager defaultManager].currentDirectoryPath
                stringByAppendingPathComponent:@"data/idempotency.sqlite3"];

        NSInteger workerCount = env[@"WORKER_COUNT"].integerValue;
        if (workerCount <= 0) {
            workerCount = 4;
        }

        IdempotencyManager *idempotencyManager =
            [[IdempotencyManager alloc] initWithDatabasePath:databasePath];

        if (idempotencyManager == nil) {

            NSLog(@"Idempotency database initialization failed");

            return EXIT_FAILURE;
        }

        RabbitMQClient *rabbitMQ =
            [[RabbitMQClient alloc] init];

        if (![rabbitMQ connect]) {

            NSLog(@"RabbitMQ initialization failed");

            return EXIT_FAILURE;
        }

        WorkerPool *workerPool =
            [[WorkerPool alloc] initWithWorkerCount:workerCount
                                 idempotencyManager:idempotencyManager];

        [workerPool start];

        HTTPServer *server =
            [[HTTPServer alloc] initWithRabbitMQClient:rabbitMQ
                                    idempotencyManager:idempotencyManager];

        BOOL started = [server start];

        [workerPool stop];

        [rabbitMQ disconnect];

        if (!started) {

            NSLog(@"HTTP Server startup failed");

            return EXIT_FAILURE;
        }
    }

    return EXIT_SUCCESS;
}
