#import "DeadlineManager.h"

@implementation DeadlineManager

+ (NSISO8601DateFormatter *)sharedFormatter {
    static NSISO8601DateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSISO8601DateFormatter alloc] init];
    });
    return formatter;
}

+ (NSTimeInterval)defaultTimeoutSeconds {
    NSString *value = [[NSProcessInfo processInfo] environment][@"REQUEST_TIMEOUT_SECONDS"];
    NSTimeInterval parsed = value.doubleValue;
    return parsed > 0.0 ? parsed : kISO8583DefaultTimeoutSeconds;
}

+ (NSDate *)deadlineFromNow {
    return [[NSDate date] dateByAddingTimeInterval:[self defaultTimeoutSeconds]];
}

+ (NSString *)iso8601StringFromDate:(NSDate *)date {
    @synchronized (self) {
        return [[self sharedFormatter] stringFromDate:date] ?: @"";
    }
}

+ (NSTimeInterval)remainingTimeUntilISO8601:(nullable NSString *)expiresAt {
    if (expiresAt.length == 0) {
        return -1.0;
    }

    NSDate *expirationDate = nil;
    @synchronized (self) {
        expirationDate = [[self sharedFormatter] dateFromString:expiresAt];
    }

    if (expirationDate == nil) {
        return -1.0;
    }

    return [expirationDate timeIntervalSinceNow];
}

+ (BOOL)isExpired:(nullable NSString *)expiresAt {
    return [self remainingTimeUntilISO8601:expiresAt] <= 0.0;
}

+ (NSString *)timeoutResponseJSONForRequestID:(nullable NSString *)requestID {
    NSString *message = [NSString stringWithFormat:
        @"Request cancelled: exceeded %.0f-second processing deadline",
        [self defaultTimeoutSeconds]];
    return [self failedResponseJSONForRequestID:requestID
                                      errorCode:@"91"
                                        message:message
                                         status:@"TIMEOUT"];
}

+ (NSString *)failedResponseJSONForRequestID:(nullable NSString *)requestID
                                   errorCode:(NSString *)errorCode
                                     message:(NSString *)message {
    return [self failedResponseJSONForRequestID:requestID
                                      errorCode:errorCode
                                        message:message
                                         status:@"FAILED"];
}

+ (NSString *)failedResponseJSONForRequestID:(nullable NSString *)requestID
                                   errorCode:(NSString *)errorCode
                                     message:(NSString *)message
                                        status:(NSString *)status {
    NSDictionary *payload = @{
        @"requestId": requestID.length > 0 ? requestID : @"UNKNOWN",
        @"status": status.length > 0 ? status : @"FAILED",
        @"errorCode": errorCode.length > 0 ? errorCode : @"96",
        @"message": message.length > 0 ? message : @"Transaction processing failed"
    };

    NSData *data = [NSJSONSerialization dataWithJSONObject:payload
                                                   options:0
                                                     error:nil];

    if (data == nil) {
        return @"{\"status\":\"FAILED\",\"errorCode\":\"96\"}";
    }

    return [[NSString alloc] initWithData:data
                                 encoding:NSUTF8StringEncoding]
           ?: @"{\"status\":\"FAILED\",\"errorCode\":\"96\"}";
}

@end
