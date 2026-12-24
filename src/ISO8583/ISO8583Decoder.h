#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ISO8583Decoder : NSObject

- (nullable NSDictionary<NSString *, NSString *> *)
decodeMessage:(NSString *)message
         error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
