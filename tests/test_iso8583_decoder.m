#import <Foundation/Foundation.h>
#import "../src/ISO8583/ISO8583Decoder.h"

int main(int argc, const char * argv[]) {

    @autoreleasepool {

        ISO8583Decoder *decoder =
            [[ISO8583Decoder alloc] init];

        NSString *message =
            @"0200"
             "3020000000000000"
             "000000"
             "000000050000"
             "777001";

        NSError *error = nil;

        NSDictionary *result =
            [decoder decodeMessage:message error:&error];

        if (result == nil) {

            NSLog(@"Decode failed: %@", error.localizedDescription);

            return EXIT_FAILURE;
        }

        NSLog(@"ISO 8583 Decode Successful");
        NSLog(@"MTI: %@", result[@"mti"]);
        NSLog(@"Bitmap: %@", result[@"bitmap"]);
        NSLog(@"DE3: %@", result[@"3"]);
        NSLog(@"DE4: %@", result[@"4"]);
        NSLog(@"DE11: %@", result[@"11"]);
    }

    return EXIT_SUCCESS;
}
