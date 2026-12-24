#include <stdio.h>
#include <string.h>

#include "../src/ISO8583/iso8583_parser.h"

static int passed = 0;
static int failed = 0;

#define ASSERT_TRUE(name, condition)                          \
    do {                                                      \
        if (condition) {                                      \
            printf("[PASS] %s\n", name);                      \
            passed++;                                         \
        } else {                                              \
            printf("[FAIL] %s\n", name);                      \
            failed++;                                         \
        }                                                     \
    } while (0)

#define ASSERT_EQUAL(name, actual, expected)                  \
    do {                                                      \
        if (strcmp((actual), (expected)) == 0) {              \
            printf("[PASS] %s\n", name);                      \
            passed++;                                         \
        } else {                                              \
            printf("[FAIL] %s\n", name);                      \
            printf("       Expected: %s\n", expected);        \
            printf("       Actual:   %s\n", actual);          \
            failed++;                                         \
        }                                                     \
    } while (0)

static const ISO8583FieldRef *fieldRef(
    const ISO8583Message *parsed,
    int fieldNumber
) {
    for (int i = 0; i < parsed->field_count; i++) {
        if (parsed->fields[i].field_number == fieldNumber) {
            return &parsed->fields[i];
        }
    }
    return NULL;
}

static int fieldEquals(
    const char *message,
    const ISO8583Message *parsed,
    int fieldNumber,
    const char *expected
) {
    const ISO8583FieldRef *ref = fieldRef(parsed, fieldNumber);
    if (ref == NULL) {
        return 0;
    }
    size_t expectedLength = strlen(expected);
    return ref->length == expectedLength &&
           memcmp(message + ref->offset, expected, expectedLength) == 0;
}

static void test_valid_message(void) {

    printf("\nTest 1: Valid ISO 8583 message\n");

    const char *message =
        "0200"
        "3020000000000000"
        "000000"
        "000000050000"
        "777001";

    ISO8583Message result;

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Parse succeeds", status == ISO8583_OK);

    if (status != ISO8583_OK) {
        printf("       Error: %s\n", iso8583_error_string(status));
        return;
    }

    ASSERT_EQUAL("MTI", result.mti, "0200");
    ASSERT_EQUAL("Primary Bitmap", result.primary_bitmap, "3020000000000000");
    ASSERT_TRUE("No secondary bitmap", result.has_secondary_bitmap == 0);
    ASSERT_TRUE("Three fields parsed", result.field_count == 3);
    ASSERT_TRUE("DE3 present", fieldRef(&result, 3) != NULL);
    ASSERT_TRUE("DE4 present", fieldRef(&result, 4) != NULL);
    ASSERT_TRUE("DE11 present", fieldRef(&result, 11) != NULL);
    ASSERT_TRUE("DE11 value", fieldEquals(message, &result, 11, "777001"));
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

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Invalid MTI rejected", status == ISO8583_ERR_INVALID_MTI);
}

static void test_missing_field(void) {

    printf("\nTest 3: Missing required field\n");

    const char *message =
        "0200"
        "3000000000000000"
        "000000"
        "000000050000";

    ISO8583Message result;

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Missing DE11 rejected", status == ISO8583_ERR_MISSING_FIELD);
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

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Invalid bitmap rejected", status == ISO8583_ERR_INVALID_BITMAP);
}

static void test_secondary_bitmap(void) {

    printf("\nTest 5: Secondary bitmap and DE65..DE128\n");

    const char *message =
        "0200"
        "F020000000808000"
        "0000000004000000"
        "16"
        "4111111111111111"
        "000000"
        "000000050000"
        "777001"
        "ATM00001"
        "050"
        "12"
        "121002003004";

    ISO8583Message result;

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Parse succeeds", status == ISO8583_OK);

    if (status != ISO8583_OK) {
        printf("       Error: %s\n", iso8583_error_string(status));
        return;
    }

    ASSERT_TRUE("Secondary bitmap present", result.has_secondary_bitmap == 1);
    ASSERT_EQUAL("Secondary bitmap", result.secondary_bitmap, "0000000004000000");
    ASSERT_TRUE("DE2", fieldEquals(message, &result, 2, "4111111111111111"));
    ASSERT_TRUE("DE41", fieldEquals(message, &result, 41, "ATM00001"));
    ASSERT_TRUE("DE49", fieldEquals(message, &result, 49, "050"));
    ASSERT_TRUE("DE102", fieldEquals(message, &result, 102, "121002003004"));
}

static void test_trailing_data(void) {

    printf("\nTest 6: Trailing data\n");

    const char *message =
        "0200"
        "3020000000000000"
        "000000"
        "000000050000"
        "777001"
        "EXTRA";

    ISO8583Message result;

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Trailing data rejected", status == ISO8583_ERR_TRAILING_DATA);
}

static void test_truncated_field(void) {

    printf("\nTest 7: Truncated field\n");

    const char *message =
        "0200"
        "3020000000000000"
        "000000"
        "00000005"
        "777001";

    ISO8583Message result;

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Truncated field rejected", status == ISO8583_ERR_TRUNCATED);
}

static void test_invalid_numeric(void) {

    printf("\nTest 8: Non-numeric value in numeric field\n");

    const char *message =
        "0200"
        "3000000000000000"
        "ABCDEF"
        "000000050000";

    ISO8583Message result;

    int status = iso8583_parse(message, strlen(message), &result);

    ASSERT_TRUE("Non-numeric DE3 rejected", status == ISO8583_ERR_INVALID_FIELD);
}

static void test_encode_roundtrip(void) {

    printf("\nTest 9: Encode and re-parse with secondary bitmap\n");

    ISO8583EncodeField fields[] = {
        { 2, "4111111111111111", 16 },
        { 3, "000000", 6 },
        { 4, "000000050000", 12 },
        { 11, "777001", 6 },
        { 41, "ATM00001", 8 },
        { 49, "050", 3 },
        { 102, "121002003004", 12 },
    };

    char encoded[512];
    size_t encodedLength = 0;

    int status = iso8583_encode(
        "0200",
        fields,
        sizeof(fields) / sizeof(fields[0]),
        encoded,
        sizeof(encoded),
        &encodedLength
    );

    ASSERT_TRUE("Encode succeeds", status == ISO8583_OK);

    if (status != ISO8583_OK) {
        printf("       Error: %s\n", iso8583_error_string(status));
        return;
    }

    ISO8583Message parsed;

    status = iso8583_parse(encoded, encodedLength, &parsed);

    ASSERT_TRUE("Re-parse succeeds", status == ISO8583_OK);
    ASSERT_TRUE("Bit 1 set for secondary bitmap", parsed.has_secondary_bitmap == 1);
    ASSERT_TRUE("All fields present", parsed.field_count == 7);
    ASSERT_TRUE("DE2 round-trips",
                fieldEquals(encoded, &parsed, 2, "4111111111111111"));
    ASSERT_TRUE("DE102 round-trips",
                fieldEquals(encoded, &parsed, 102, "121002003004"));
}

static void test_encode_validation(void) {

    printf("\nTest 10: Encode validation\n");

    ISO8583EncodeField badLength[] = {
        { 3, "000000", 6 },
        { 4, "123", 3 },
    };

    char encoded[256];
    size_t encodedLength = 0;

    int status = iso8583_encode("0200", badLength, 2,
                                encoded, sizeof(encoded), &encodedLength);

    ASSERT_TRUE("Fixed-length mismatch rejected",
                status == ISO8583_ERR_INVALID_LENGTH);

    ISO8583EncodeField duplicate[] = {
        { 3, "000000", 6 },
        { 3, "000000", 6 },
    };

    status = iso8583_encode("0200", duplicate, 2,
                            encoded, sizeof(encoded), &encodedLength);

    ASSERT_TRUE("Duplicate field rejected",
                status == ISO8583_ERR_DUPLICATE_FIELD);

    ISO8583EncodeField nonNumeric[] = {
        { 3, "ABCDEF", 6 },
    };

    status = iso8583_encode("0200", nonNumeric, 1,
                            encoded, sizeof(encoded), &encodedLength);

    ASSERT_TRUE("Non-numeric field rejected",
                status == ISO8583_ERR_INVALID_FIELD);
}

static void test_full_spec_table(void) {

    printf("\nTest 11: Full DE1..DE128 spec table\n");

    for (int i = 1; i <= ISO8583_MAX_BITMAP_FIELDS; i++) {
        const ISO8583FieldSpec *spec = iso8583_field_spec(i);
        if (spec == NULL || spec->field_number != i || spec->length <= 0) {
            printf("[FAIL] Missing or invalid spec for DE%d\n", i);
            failed++;
            return;
        }
    }

    ASSERT_TRUE("All DE1..DE128 specs present", 1);
    ASSERT_TRUE("Out-of-range field rejected", iso8583_field_spec(0) == NULL);
    ASSERT_TRUE("Out-of-range field rejected (129)",
                iso8583_field_spec(129) == NULL);
}

int main(void) {

    printf("====================================\n");
    printf("ISO 8583 Parser Unit Tests\n");
    printf("====================================\n");

    test_valid_message();
    test_invalid_mti();
    test_missing_field();
    test_invalid_bitmap();
    test_secondary_bitmap();
    test_trailing_data();
    test_truncated_field();
    test_invalid_numeric();
    test_encode_roundtrip();
    test_encode_validation();
    test_full_spec_table();

    printf("\n====================================\n");
    printf("Test Results\n");
    printf("====================================\n");

    printf("Passed: %d\n", passed);
    printf("Failed: %d\n", failed);

    return failed == 0 ? 0 : 1;
}
