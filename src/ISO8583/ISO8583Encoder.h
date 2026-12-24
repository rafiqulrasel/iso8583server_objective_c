#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ISO8583Encoder : NSObject

- (nullable NSString *)encodeMessage:
    (NSDictionary<NSString *, NSString *> *)fields
    error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
