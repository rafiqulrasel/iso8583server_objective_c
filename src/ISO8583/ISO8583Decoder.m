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

    ISO8583Message parsedMessage;

    int status = iso8583_parse(
        data.bytes,
        data.length,
        &parsedMessage
    );

    if (status != 0) {

        if (error) {
            *error = [NSError errorWithDomain:ISO8583DecoderErrorDomain
                                         code:status
                                     userInfo:@{
                NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:
                     @"ISO 8583 parsing failed. Error code: %d",
                     status]
            }];
        }

        return nil;
    }

    NSMutableDictionary *fields =
        [NSMutableDictionary dictionary];

    fields[@"mti"] = [NSString stringWithUTF8String:parsedMessage.mti];
    fields[@"bitmap"] = [NSString stringWithUTF8String:parsedMessage.bitmap];

    if (parsedMessage.has_secondary_bitmap) {
        fields[@"secondaryBitmap"] =
            [NSString stringWithUTF8String:parsedMessage.secondary_bitmap];
    }

    if (parsedMessage.has_de2)   fields[@"2"]   = [NSString stringWithUTF8String:parsedMessage.de2];
    if (parsedMessage.has_de3)   fields[@"3"]   = [NSString stringWithUTF8String:parsedMessage.de3];
    if (parsedMessage.has_de4)   fields[@"4"]   = [NSString stringWithUTF8String:parsedMessage.de4];
    if (parsedMessage.has_de11)  fields[@"11"]  = [NSString stringWithUTF8String:parsedMessage.de11];
    if (parsedMessage.has_de18)  fields[@"18"]  = [NSString stringWithUTF8String:parsedMessage.de18];
    if (parsedMessage.has_de22)  fields[@"22"]  = [NSString stringWithUTF8String:parsedMessage.de22];
    if (parsedMessage.has_de25)  fields[@"25"]  = [NSString stringWithUTF8String:parsedMessage.de25];
    if (parsedMessage.has_de37)  fields[@"37"]  = [NSString stringWithUTF8String:parsedMessage.de37];
    if (parsedMessage.has_de38)  fields[@"38"]  = [NSString stringWithUTF8String:parsedMessage.de38];
    if (parsedMessage.has_de39)  fields[@"39"]  = [NSString stringWithUTF8String:parsedMessage.de39];
    if (parsedMessage.has_de41)  fields[@"41"]  = [NSString stringWithUTF8String:parsedMessage.de41];
    if (parsedMessage.has_de42)  fields[@"42"]  = [NSString stringWithUTF8String:parsedMessage.de42];
    if (parsedMessage.has_de43)  fields[@"43"]  = [NSString stringWithUTF8String:parsedMessage.de43];
    if (parsedMessage.has_de49)  fields[@"49"]  = [NSString stringWithUTF8String:parsedMessage.de49];
    if (parsedMessage.has_de54)  fields[@"54"]  = [NSString stringWithUTF8String:parsedMessage.de54];
    if (parsedMessage.has_de102) fields[@"102"] = [NSString stringWithUTF8String:parsedMessage.de102];

    return [fields copy];
}

@end
