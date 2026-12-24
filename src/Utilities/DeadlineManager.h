#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

static const NSTimeInterval kISO8583DefaultTimeoutSeconds = 15.0;

@interface DeadlineManager : NSObject

+ (NSTimeInterval)defaultTimeoutSeconds;

+ (NSDate *)deadlineFromNow;

+ (NSString *)iso8601StringFromDate:(NSDate *)date;

+ (NSTimeInterval)remainingTimeUntilISO8601:(nullable NSString *)expiresAt;

+ (BOOL)isExpired:(nullable NSString *)expiresAt;

+ (NSString *)timeoutResponseJSONForRequestID:(nullable NSString *)requestID;

+ (NSString *)failedResponseJSONForRequestID:(nullable NSString *)requestID
                                   errorCode:(NSString *)errorCode
                                     message:(NSString *)message;

@end

NS_ASSUME_NONNULL_END
