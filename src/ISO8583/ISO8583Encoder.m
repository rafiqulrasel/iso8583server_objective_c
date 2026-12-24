#import "ISO8583Encoder.h"
#import "iso8583_parser.h"

static NSString * const EncoderErrorDomain =
    @"com.iso8583.encoder";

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

    NSUInteger count = dataFields.count;

    if (count > ISO8583_MAX_FIELDS) {
        if (error) {
            *error = [NSError errorWithDomain:EncoderErrorDomain
                                         code:ISO8583_ERR_TOO_MANY_FIELDS
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"Too many data elements"
            }];
        }
        return nil;
    }

    NSMutableArray<NSString *> *keys =
        [NSMutableArray arrayWithCapacity:count];
    NSMutableData *valuesData = [NSMutableData data];

    for (NSString *key in dataFields) {

        if (![key isKindOfClass:[NSString class]]) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:ISO8583_ERR_UNSUPPORTED_FIELD
                                         userInfo:@{
                    NSLocalizedDescriptionKey: @"Field key must be a string"
                }];
            }
            return nil;
        }

        NSString *value = dataFields[key];

        if (![value isKindOfClass:[NSString class]]) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:1004
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:
                         @"Invalid value type for field %@", key]
                }];
            }
            return nil;
        }

        NSData *ascii = [value dataUsingEncoding:NSASCIIStringEncoding];
        if (ascii == nil) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:ISO8583_ERR_INVALID_FIELD
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:
                         @"Field %@ contains non-ASCII characters", key]
                }];
            }
            return nil;
        }

        [keys addObject:key];
        [valuesData appendData:ascii];
    }

    /* Build the C encode field array referencing slices of valuesData. */
    ISO8583EncodeField encodeFields[ISO8583_MAX_FIELDS];
    NSUInteger fieldIndex = 0;
    NSUInteger valueOffset = 0;
    const char *valueBytes = (const char *)valuesData.bytes;

    for (NSUInteger i = 0; i < keys.count; i++) {

        NSString *key = keys[i];
        NSString *value = dataFields[key];
        NSData *ascii = [value dataUsingEncoding:NSASCIIStringEncoding];

        if (ascii == nil) {
            ascii = [NSData data];
        }

        int fieldNumber = key.intValue;
        BOOL validKey =
            key.length > 0 &&
            fieldNumber >= 2 &&
            fieldNumber <= ISO8583_MAX_BITMAP_FIELDS &&
            [key isEqualToString:[NSString stringWithFormat:@"%d", fieldNumber]];

        if (!validKey) {
            if (error) {
                *error = [NSError errorWithDomain:EncoderErrorDomain
                                             code:ISO8583_ERR_UNSUPPORTED_FIELD
                                         userInfo:@{
                    NSLocalizedDescriptionKey:
                        [NSString stringWithFormat:
                         @"Unsupported field: %@", key]
                }];
            }
            return nil;
        }

        encodeFields[fieldIndex].field_number = fieldNumber;
        encodeFields[fieldIndex].value = valueBytes + valueOffset;
        encodeFields[fieldIndex].length = ascii.length;
        fieldIndex++;
        valueOffset += ascii.length;
    }

    size_t outputSize = 4 + 16 + 16 + valuesData.length +
        (count * 3) + 1;

    char *output = malloc(outputSize);

    if (output == NULL) {
        if (error) {
            *error = [NSError errorWithDomain:EncoderErrorDomain
                                         code:ISO8583_ERR_BUFFER_TOO_SMALL
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"Out of memory"
            }];
        }
        return nil;
    }

    size_t outputLength = 0;

    int status = iso8583_encode(
        mti.UTF8String,
        encodeFields,
        fieldIndex,
        output,
        outputSize,
        &outputLength
    );

    if (status != ISO8583_OK) {
        free(output);

        if (error) {
            *error = [NSError errorWithDomain:EncoderErrorDomain
                                         code:status
                                     userInfo:@{
                NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:
                     @"ISO 8583 encoding failed (%d): %s",
                     status,
                     iso8583_error_string(status)]
            }];
        }
        return nil;
    }

    NSString *result = [[NSString alloc]
        initWithBytes:output
               length:outputLength
             encoding:NSASCIIStringEncoding];

    free(output);

    return result;
}

@end
