#import <Foundation/Foundation.h>

#import "../src/ISO8583/ISO8583Encoder.h"
#import "../src/ISO8583/ISO8583Decoder.h"

int main(void) {

    @autoreleasepool {

        ISO8583Encoder *encoder =
            [[ISO8583Encoder alloc] init];

        ISO8583Decoder *decoder =
            [[ISO8583Decoder alloc] init];

        NSDictionary *original = @{
            @"mti": @"0200",
            @"fields": @{
                @"3": @"000000",
                @"4": @"000000050000",
                @"11": @"777001"
            }
        };

        NSError *error = nil;

        // Step 1: Encode JSON into ISO 8583
        NSString *message =
            [encoder encodeMessage:original error:&error];

        if (!message) {
            NSLog(@"Encoding failed: %@", error);
            return EXIT_FAILURE;
        }

        NSLog(@"1. Encoding successful");
        NSLog(@"ISO8583 Message: %@", message);

        // Step 2: Decode ISO 8583 message
        NSDictionary *decoded =
            [decoder decodeMessage:message error:&error];

        if (!decoded) {
            NSLog(@"Decoding failed: %@", error);
            return EXIT_FAILURE;
        }

        NSLog(@"2. Decoding successful");

        // Step 3: Compare original and decoded fields
        NSDictionary *originalFields = original[@"fields"];

        BOOL isValid =
            [original[@"mti"] isEqualToString:decoded[@"mti"]] &&
            [originalFields[@"3"] isEqualToString:decoded[@"3"]] &&
            [originalFields[@"4"] isEqualToString:decoded[@"4"]] &&
            [originalFields[@"11"] isEqualToString:decoded[@"11"]];

        if (!isValid) {
            NSLog(@"3. Round-trip test FAILED");
            return EXIT_FAILURE;
        }

        NSLog(@"3. Round-trip test PASSED");

        NSLog(@"MTI: %@", decoded[@"mti"]);
        NSLog(@"DE3: %@", decoded[@"3"]);
        NSLog(@"DE4: %@", decoded[@"4"]);
        NSLog(@"DE11: %@", decoded[@"11"]);
    }

    return EXIT_SUCCESS;
}
