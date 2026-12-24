
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, IdempotencyResult) {
    IdempotencyResultNew = 0,
    IdempotencyResultExisting,
    IdempotencyResultConflict,
    IdempotencyResultError
};

@interface IdempotencyManager : NSObject

- (instancetype)initWithDatabasePath:(NSString *)databasePath;

- (IdempotencyResult)claimRequestWithMerchantID:(NSString *)merchantID
                                  idempotencyKey:(NSString *)idempotencyKey
                                    payloadJSON:(NSString *)payloadJSON
                                      oldStatus:(NSString * _Nullable * _Nullable)oldStatus
                                    oldResponse:(NSString * _Nullable * _Nullable)oldResponse;

- (BOOL)updateStatus:(NSString *)status
        responseJSON:(nullable NSString *)responseJSON
          merchantID:(NSString *)merchantID
       idempotencyKey:(NSString *)idempotencyKey;

- (BOOL)fetchRecordWithMerchantID:(NSString *)merchantID
                   idempotencyKey:(NSString *)idempotencyKey
                           status:(NSString * _Nullable * _Nullable)status
                     responseJSON:(NSString * _Nullable * _Nullable)responseJSON;

@end

NS_ASSUME_NONNULL_END

