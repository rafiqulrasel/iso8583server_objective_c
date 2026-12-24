#import "ISO8583Encoder.h"

static NSString * const EncoderErrorDomain =
    @"com.iso8583.encoder";

static void setBitmapBit(unsigned char bitmap[8], int bit1Based) {
    int zeroBased = bit1Based - 1;
    int byteIndex = zeroBased / 8;
    int bitIndex = zeroBased % 8;
    bitmap[byteIndex] |= (unsigned char)(0x80 >> bitIndex);
}

static NSString *bitmapBytesToHex(const unsigned char bitmap[8]) {
    return [NSString stringWithFormat:
            @"%02X%02X%02X%02X%02X%02X%02X%02X",
            bitmap[0], bitmap[1], bitmap[2], bitmap[3],
            bitmap[4], bitmap[5], bitmap[6], bitmap[7]];
}

@implementation ISO8583Encoder

- (NSString *)encodeMessage:
    (NSDictionary<NSString *, NSString *> *)fields
    error:(NSError **)error {

    NSString *mti = fields[@"mti"];
    id rawDataFields = fields[@"fields"];

    if (![rawDataFields isKindOfClass:[NSDictionary class]]) {
        if (error) {
            *error = [NSError errorWithDomain:EncoderErrorDomain
                                         code:1006
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"Fields must be a JSON object"
            }];
        }
        return nil;
    }

    NSDictionary<NSString *, NSString *> *dataFields =
        (NSDictionary<NSString *, NSString *> *)rawDataFields;

    if (![mti isKindOfClass:[NSString class]] || mti.length != 4) {
        if (error) {
            *error = [NSError errorWithDomain:EncoderErrorDomain
                                         code:1001
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"Invalid MTI or fields"
            }];
        }
        return nil;
    }

    NSArray<NSNumber *> *orderedFields = @[
        @2, @3, @4, @11, @18, @22, @25, @37, @38, @39, @41, @42, @43, @49, @54, @102
    ];
    NSSet<NSString *> *supportedKeys = [NSSet setWithArray:@[
        @"2", @"3", @"4", @"11", @"18", @"22", @"25", @"37", @"38", @"39", @"41", @"42", @"43", @"49", @"54", @"102"
    ]];
    NSArray<NSString *> *mandatoryKeys = @[@"3", @"4", @"11"];

    NSDictionary<NSString *, NSNumber *> *fixedLengths = @{
        @"3": @6,
        @"4": @12,
        @"11": @6,
        @"18": @4,
        @"22": @3,
        @"25": @2,
        @"37": @12,
        @"38": @6,
        @"39": @2,
        @"41": @8,
        @"42": @15,
        @"43": @40,
        @"49": @3
    };
    NSDictionary<NSString *, NSNumber *> *varPrefixes = @{
        @"2": @2,
        @"54": @3,
        @"102": @2
    };
    NSSet<NSString *> *numericOnlyKeys = [NSSet setWithArray:@[
        @"2", @"3", @"4", @"11", @"18", @"22", @"25", @"49"
    ]];

    NSCharacterSet *nonDigits =
        [[NSCharacterSet decimalDigitCharacterSet] invertedSet];

    for (NSString *key in dataFields) {
        if (![supportedKeys containsObject:key]) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:1002
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"Unsupported field: %@", key]
                }];
            }
            return nil;
        }
    }

    for (NSString *key in mandatoryKeys) {
        if (![dataFields[key] isKindOfClass:[NSString class]]) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:1003
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"Missing field: %@", key]
                }];
            }
            return nil;
        }
    }

    unsigned char primaryBitmap[8] = {0};
    unsigned char secondaryBitmap[8] = {0};
    BOOL hasSecondary = NO;

    NSMutableString *body = [NSMutableString string];

    for (NSNumber *fieldNumObj in orderedFields) {
        int fieldNum = fieldNumObj.intValue;
        NSString *key = fieldNumObj.stringValue;
        NSString *value = dataFields[key];

        if (value == nil) {
            continue;
        }

        if (![value isKindOfClass:[NSString class]]) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:1004
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"Invalid value type for field %@", key]
                }];
            }
            return nil;
        }

        if ([numericOnlyKeys containsObject:key] &&
            [value rangeOfCharacterFromSet:nonDigits].location != NSNotFound) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:1005
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:@"Non-numeric value in field %@", key]
                }];
            }
            return nil;
        }

        if (fixedLengths[key] != nil) {
            NSUInteger expectedLength = fixedLengths[key].unsignedIntegerValue;
            if (value.length != expectedLength) {
                if (error) {
                    *error = [NSError errorWithDomain:EncoderErrorDomain
                                                 code:1004
                                             userInfo:@{
                        NSLocalizedDescriptionKey:
                            [NSString stringWithFormat:@"Invalid length for field %@", key]
                    }];
                }
                return nil;
            }
            [body appendString:value];
        } else if (varPrefixes[key] != nil) {
            NSUInteger prefixDigits = varPrefixes[key].unsignedIntegerValue;
            if (prefixDigits == 2) {
                [body appendFormat:@"%02lu%@", (unsigned long)value.length, value];
            } else {
                [body appendFormat:@"%03lu%@", (unsigned long)value.length, value];
            }
        }

        if (fieldNum <= 64) {
            setBitmapBit(primaryBitmap, fieldNum);
        } else {
            hasSecondary = YES;
            setBitmapBit(secondaryBitmap, fieldNum - 64);
        }
    }

    if (hasSecondary) {
        setBitmapBit(primaryBitmap, 1);
    }

    NSMutableString *message = [NSMutableString stringWithString:mti];
    [message appendString:bitmapBytesToHex(primaryBitmap)];
    if (hasSecondary) {
        [message appendString:bitmapBytesToHex(secondaryBitmap)];
    }
    [message appendString:body];

    return [message copy];
}

@end
