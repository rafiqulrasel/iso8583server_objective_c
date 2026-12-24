#import "ISO8583Decoder.h"
#import "iso8583_parser.h"

static NSString * const ISO8583DecoderErrorDomain =
    @"com.iso8583.decoder";

@implementation ISO8583Decoder

- (NSDictionary<NSString *, NSString *> *)decodeMessage:
    (NSString *)message
    error:(NSError **)error {

    if (message.length == 0) {

        if (error) {
            *error = [NSError errorWithDomain:ISO8583DecoderErrorDomain
                                         code:1001
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"ISO 8583 message is empty"
            }];
        }

        return nil;
    }

    NSData *data = [message dataUsingEncoding:NSUTF8StringEncoding];

    if (data == nil) {

        if (error) {
            *error = [NSError errorWithDomain:ISO8583DecoderErrorDomain
                                         code:ISO8583_ERR_INVALID_ARGUMENT
                                     userInfo:@{
                NSLocalizedDescriptionKey: @"ISO 8583 message is not valid UTF-8"
            }];
        }

        return nil;
    }

    ISO8583Message parsedMessage;

    int status = iso8583_parse(
        data.bytes,
        data.length,
        &parsedMessage
    );

    if (status != ISO8583_OK) {

        if (error) {
            *error = [NSError errorWithDomain:ISO8583DecoderErrorDomain
                                         code:status
                                     userInfo:@{
                NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:
                     @"ISO 8583 parsing failed (%d): %s",
                     status,
                     iso8583_error_string(status)]
            }];
        }

        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *fields =
        [NSMutableDictionary dictionary];

    fields[@"mti"] = [NSString stringWithUTF8String:parsedMessage.mti];
    fields[@"bitmap"] = [NSString stringWithUTF8String:parsedMessage.primary_bitmap];

    if (parsedMessage.has_secondary_bitmap) {
        fields[@"secondaryBitmap"] =
            [NSString stringWithUTF8String:parsedMessage.secondary_bitmap];
    }

    const char *bytes = (const char *)data.bytes;

    for (int i = 0; i < parsedMessage.field_count; i++) {

        ISO8583FieldRef ref = parsedMessage.fields[i];

        NSString *value = [[NSString alloc]
            initWithBytes:bytes + ref.offset
                   length:ref.length
                 encoding:NSASCIIStringEncoding];

        if (value == nil) {
            value = @"";
        }

        fields[[NSString stringWithFormat:@"%d", ref.field_number]] = value;
    }

    return [fields copy];
}

@end
