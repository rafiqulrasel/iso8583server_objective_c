#include <stdio.h>
#include <string.h>

#include "../src/ISO8583/iso8583_parser.h"

static int passed = 0;
static int failed = 0;

#define ASSERT_EQUAL(name, actual, expected)                  \
    do {                                                       \
        if (strcmp((actual), (expected)) == 0) {              \
            printf("[PASS] %s\n", name);                       \
            passed++;                                          \
        } else {                                               \
            printf("[FAIL] %s\n", name);                       \
            printf("       Expected: %s\n", expected);         \
            printf("       Actual:   %s\n", actual);           \
            failed++;                                          \
        }                                                      \
    } while (0)

static void test_valid_message(void) {

    printf("\nTest 1: Valid ISO 8583 message\n");

    const char *message =
        "0200"
        "3020000000000000"
        "000000"
        "000000050000"
        "777001";

    ISO8583Message result;

    int status = iso8583_parse(
        message,
        strlen(message),
        &result
    );

    if (status != 0) {
        printf("[FAIL] Parser returned error: %d\n", status);
        failed++;
        return;
    }

    ASSERT_EQUAL("MTI", result.mti, "0200");

    ASSERT_EQUAL(
        "Primary Bitmap",
        result.bitmap,
        "3020000000000000"
    );

    ASSERT_EQUAL("DE3", result.de3, "000000");

    ASSERT_EQUAL("DE4", result.de4, "000000050000");

    ASSERT_EQUAL("DE11", result.de11, "777001");
}

static void test_invalid_mti(void) {

    printf("\nTest 2: Invalid MTI\n");

    const char *message =
        "ABCD"
        "3020000000000000"
        "000000"
        "000000050000"
        "777001";

    ISO8583Message result;

    int status = iso8583_parse(
        message,
        strlen(message),
        &result
    );

    if (status == -3) {
        printf("[PASS] Invalid MTI rejected\n");
        passed++;
    } else {
        printf("[FAIL] Invalid MTI not rejected\n");
        failed++;
    }
}

static void test_missing_field(void) {

    printf("\nTest 3: Missing required field\n");

    const char *message =
        "0200"
        "3000000000000000"
        "000000"
        "000000050000";

    ISO8583Message result;

    int status = iso8583_parse(
        message,
        strlen(message),
        &result
    );

    if (status == -10) {
        printf("[PASS] Missing DE11 rejected\n");
        passed++;
    } else {
        printf("[FAIL] Missing DE11 not rejected\n");
        failed++;
    }
}

static void test_invalid_bitmap(void) {

    printf("\nTest 4: Invalid bitmap\n");

    const char *message =
        "0200"
        "ZZZZ000000000000"
        "000000"
        "000000050000"
        "777001";

    ISO8583Message result;

    int status = iso8583_parse(
        message,
        strlen(message),
        &result
    );

    if (status == -4) {
        printf("[PASS] Invalid bitmap rejected\n");
        passed++;
    } else {
        printf("[FAIL] Invalid bitmap not rejected\n");
        failed++;
    }
}

int main(void) {

    printf("====================================\n");
    printf("ISO 8583 Parser Unit Tests\n");
    printf("====================================\n");

    test_valid_message();
    test_invalid_mti();
    test_missing_field();
    test_invalid_bitmap();

    printf("\n====================================\n");
    printf("Test Results\n");
    printf("====================================\n");

    printf("Passed: %d\n", passed);
    printf("Failed: %d\n", failed);

    return failed == 0 ? 0 : 1;
}
