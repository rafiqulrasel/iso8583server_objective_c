#include "iso8583_parser.h"

#include <ctype.h>
#include <string.h>

static int is_hex_string(const char *text, size_t length) {
    for (size_t i = 0; i < length; i++) {
        if (!isxdigit((unsigned char) text[i])) {
            return 0;
        }
    }
    return 1;
}

static int is_numeric_string(const char *text, size_t length) {
    for (size_t i = 0; i < length; i++) {
        if (!isdigit((unsigned char) text[i])) {
            return 0;
        }
    }
    return 1;
}

static int hex_pair_to_byte(const char *text) {
    int high = isdigit((unsigned char) text[0])
        ? text[0] - '0'
        : tolower((unsigned char) text[0]) - 'a' + 10;

    int low = isdigit((unsigned char) text[1])
        ? text[1] - '0'
        : tolower((unsigned char) text[1]) - 'a' + 10;

    return (high << 4) | low;
}

static int bitmap_has_field(const char *bitmap, int field_offset_1based) {
    int zero_based_bit = field_offset_1based - 1;
    int byte_index = zero_based_bit / 8;
    int bit_index = zero_based_bit % 8;

    int byte_value = hex_pair_to_byte(bitmap + (byte_index * 2));

    return (byte_value & (0x80 >> bit_index)) != 0;
}

static int message_has_field(
    const char *primary_bitmap,
    const char *secondary_bitmap,
    int has_secondary,
    int field_number
) {
    if (field_number >= 1 && field_number <= 64) {
        return bitmap_has_field(primary_bitmap, field_number);
    }
    if (has_secondary && field_number >= 65 && field_number <= 128) {
        return bitmap_has_field(secondary_bitmap, field_number - 64);
    }
    return 0;
}

static int parse_fixed_field(
    const char *input,
    size_t input_length,
    size_t *offset,
    size_t field_length,
    int numeric_only,
    char *destination
) {
    if (*offset + field_length > input_length) {
        return -7;
    }

    if (numeric_only && !is_numeric_string(input + *offset, field_length)) {
        return -8;
    }

    memcpy(destination, input + *offset, field_length);
    destination[field_length] = '\0';
    *offset += field_length;
    return 0;
}

static int parse_var_field(
    const char *input,
    size_t input_length,
    size_t *offset,
    size_t prefix_digits,
    size_t max_length,
    int numeric_only,
    char *destination
) {
    if (*offset + prefix_digits > input_length) {
        return -7;
    }

    size_t field_length = 0;
    for (size_t i = 0; i < prefix_digits; i++) {
        char ch = input[*offset + i];
        if (!isdigit((unsigned char) ch)) {
            return -8;
        }
        field_length = (field_length * 10) + (size_t)(ch - '0');
    }

    if (field_length > max_length) {
        return -7;
    }

    *offset += prefix_digits;

    return parse_fixed_field(
        input,
        input_length,
        offset,
        field_length,
        numeric_only,
        destination
    );
}

int iso8583_parse(
    const char *input,
    size_t input_length,
    ISO8583Message *output
) {
    if (input == NULL || output == NULL) {
        return -1;
    }

    if (input_length < 20) {
        return -2;
    }

    memset(output, 0, sizeof(*output));

    /* MTI: four numeric ASCII characters */
    if (!is_numeric_string(input, 4)) {
        return -3;
    }

    memcpy(output->mti, input, 4);
    output->mti[4] = '\0';

    /* Primary bitmap: 16 hexadecimal ASCII characters */
    const char *primary_bitmap = input + 4;

    if (!is_hex_string(primary_bitmap, 16)) {
        return -4;
    }

    memcpy(output->bitmap, primary_bitmap, 16);
    output->bitmap[16] = '\0';

    size_t offset = 20;
    const char *secondary_bitmap = NULL;
    int max_field = 64;

    /* Optional secondary bitmap when bit 1 is set */
    if (bitmap_has_field(primary_bitmap, 1)) {
        if (input_length < 36) {
            return -5;
        }
        secondary_bitmap = input + 20;
        if (!is_hex_string(secondary_bitmap, 16)) {
            return -5;
        }
        memcpy(output->secondary_bitmap, secondary_bitmap, 16);
        output->secondary_bitmap[16] = '\0';
        output->has_secondary_bitmap = 1;
        offset = 36;
        max_field = 128;
    }

    for (int field = 2; field <= max_field; field++) {
        if (!message_has_field(
                primary_bitmap,
                secondary_bitmap,
                output->has_secondary_bitmap,
                field)) {
            continue;
        }

        int rc = 0;

        switch (field) {
            case 2:
                rc = parse_var_field(input, input_length, &offset, 2, 19, 1, output->de2);
                output->has_de2 = 1;
                break;

            case 3:
                rc = parse_fixed_field(input, input_length, &offset, 6, 1, output->de3);
                output->has_de3 = 1;
                break;

            case 4:
                rc = parse_fixed_field(input, input_length, &offset, 12, 1, output->de4);
                output->has_de4 = 1;
                break;

            case 11:
                rc = parse_fixed_field(input, input_length, &offset, 6, 1, output->de11);
                output->has_de11 = 1;
                break;

            case 18:
                rc = parse_fixed_field(input, input_length, &offset, 4, 1, output->de18);
                output->has_de18 = 1;
                break;

            case 22:
                rc = parse_fixed_field(input, input_length, &offset, 3, 1, output->de22);
                output->has_de22 = 1;
                break;

            case 25:
                rc = parse_fixed_field(input, input_length, &offset, 2, 1, output->de25);
                output->has_de25 = 1;
                break;

            case 37:
                rc = parse_fixed_field(input, input_length, &offset, 12, 0, output->de37);
                output->has_de37 = 1;
                break;

            case 38:
                rc = parse_fixed_field(input, input_length, &offset, 6, 0, output->de38);
                output->has_de38 = 1;
                break;

            case 39:
                rc = parse_fixed_field(input, input_length, &offset, 2, 0, output->de39);
                output->has_de39 = 1;
                break;

            case 41:
                rc = parse_fixed_field(input, input_length, &offset, 8, 0, output->de41);
                output->has_de41 = 1;
                break;

            case 42:
                rc = parse_fixed_field(input, input_length, &offset, 15, 0, output->de42);
                output->has_de42 = 1;
                break;

            case 43:
                rc = parse_fixed_field(input, input_length, &offset, 40, 0, output->de43);
                output->has_de43 = 1;
                break;

            case 49:
                rc = parse_fixed_field(input, input_length, &offset, 3, 1, output->de49);
                output->has_de49 = 1;
                break;

            case 54:
                rc = parse_var_field(input, input_length, &offset, 3, 120, 0, output->de54);
                output->has_de54 = 1;
                break;

            case 102:
                rc = parse_var_field(input, input_length, &offset, 2, 28, 0, output->de102);
                output->has_de102 = 1;
                break;

            default:
                return -6;
        }

        if (rc != 0) {
            return rc;
        }
    }

    /* Reject trailing bytes and missing mandatory fields. */
    if (offset != input_length) {
        return -9;
    }

    if (!output->has_de3 ||
        !output->has_de4 ||
        !output->has_de11) {
        return -10;
    }

    return 0;
}
