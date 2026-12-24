#import <Foundation/Foundation.h>
#import "../src/ISO8583/ISO8583Encoder.h"

int main(void) {

    @autoreleasepool {

        ISO8583Encoder *encoder =
            [[ISO8583Encoder alloc] init];

        NSDictionary *input = @{
            @"mti": @"0200",
            @"fields": @{
                @"3": @"000000",
                @"4": @"000000050000",
                @"11": @"777001"
            }
        };

        NSError *error = nil;

        NSString *message =
            [encoder encodeMessage:input error:&error];

        if (!message) {
            NSLog(@"Encoding failed: %@", error);
            return EXIT_FAILURE;
        }

        NSLog(@"ISO 8583 Encoding Successful");
        NSLog(@"Message: %@", message);
    }

    return EXIT_SUCCESS;
}
