#include "iso8583_parser.h"

#include <ctype.h>
#include <string.h>

/*
 * ISO 8583:1987/1993 data element specification table (DE1..DE128).
 *
 * Values are transmitted as ASCII text. Binary fields (bitmaps, PIN
 * blocks, MACs) are represented as uppercase/lowercase hex characters,
 * so a "b 64" field occupies 16 hex characters on the wire.
 *
 * Format:
 *   ISO8583_FORMAT_NUMERIC - digits only
 *   ISO8583_FORMAT_ALPHA   - printable ASCII (a, an, ans, z, x+n)
 *   ISO8583_FORMAT_BINARY  - hexadecimal characters
 */
#define FIX(n, f, l) { n, f, ISO8583_LENGTH_FIXED, l }
#define LL(n, f, l)  { n, f, ISO8583_LENGTH_LL, l }
#define LLL(n, f, l) { n, f, ISO8583_LENGTH_LLL, l }

static const ISO8583FieldSpec kFieldSpecs[ISO8583_MAX_BITMAP_FIELDS + 1] = {
    [1]   = FIX(1,   ISO8583_FORMAT_BINARY,  16),
    [2]   = LL (2,   ISO8583_FORMAT_NUMERIC, 19),
    [3]   = FIX(3,   ISO8583_FORMAT_NUMERIC,  6),
    [4]   = FIX(4,   ISO8583_FORMAT_NUMERIC, 12),
    [5]   = FIX(5,   ISO8583_FORMAT_NUMERIC, 12),
    [6]   = FIX(6,   ISO8583_FORMAT_NUMERIC, 12),
    [7]   = FIX(7,   ISO8583_FORMAT_NUMERIC, 10),
    [8]   = FIX(8,   ISO8583_FORMAT_NUMERIC,  8),
    [9]   = FIX(9,   ISO8583_FORMAT_NUMERIC,  8),
    [10]  = FIX(10,  ISO8583_FORMAT_NUMERIC,  8),
    [11]  = FIX(11,  ISO8583_FORMAT_NUMERIC,  6),
    [12]  = FIX(12,  ISO8583_FORMAT_NUMERIC,  6),
    [13]  = FIX(13,  ISO8583_FORMAT_NUMERIC,  4),
    [14]  = FIX(14,  ISO8583_FORMAT_NUMERIC,  4),
    [15]  = FIX(15,  ISO8583_FORMAT_NUMERIC,  4),
    [16]  = FIX(16,  ISO8583_FORMAT_NUMERIC,  4),
    [17]  = FIX(17,  ISO8583_FORMAT_NUMERIC,  4),
    [18]  = FIX(18,  ISO8583_FORMAT_NUMERIC,  4),
    [19]  = FIX(19,  ISO8583_FORMAT_NUMERIC,  3),
    [20]  = FIX(20,  ISO8583_FORMAT_NUMERIC,  3),
    [21]  = FIX(21,  ISO8583_FORMAT_NUMERIC,  3),
    [22]  = FIX(22,  ISO8583_FORMAT_NUMERIC,  3),
    [23]  = FIX(23,  ISO8583_FORMAT_NUMERIC,  3),
    [24]  = FIX(24,  ISO8583_FORMAT_NUMERIC,  3),
    [25]  = FIX(25,  ISO8583_FORMAT_NUMERIC,  2),
    [26]  = FIX(26,  ISO8583_FORMAT_NUMERIC,  2),
    [27]  = FIX(27,  ISO8583_FORMAT_NUMERIC,  1),
    [28]  = FIX(28,  ISO8583_FORMAT_ALPHA,    8),
    [29]  = FIX(29,  ISO8583_FORMAT_ALPHA,    8),
    [30]  = FIX(30,  ISO8583_FORMAT_ALPHA,    8),
    [31]  = FIX(31,  ISO8583_FORMAT_ALPHA,    8),
    [32]  = LL (32,  ISO8583_FORMAT_NUMERIC, 11),
    [33]  = LL (33,  ISO8583_FORMAT_NUMERIC, 11),
    [34]  = LL (34,  ISO8583_FORMAT_ALPHA,   28),
    [35]  = LL (35,  ISO8583_FORMAT_ALPHA,   37),
    [36]  = LLL(36,  ISO8583_FORMAT_ALPHA,  104),
    [37]  = FIX(37,  ISO8583_FORMAT_ALPHA,   12),
    [38]  = FIX(38,  ISO8583_FORMAT_ALPHA,    6),
    [39]  = FIX(39,  ISO8583_FORMAT_ALPHA,    2),
    [40]  = FIX(40,  ISO8583_FORMAT_ALPHA,    3),
    [41]  = FIX(41,  ISO8583_FORMAT_ALPHA,    8),
    [42]  = FIX(42,  ISO8583_FORMAT_ALPHA,   15),
    [43]  = FIX(43,  ISO8583_FORMAT_ALPHA,   40),
    [44]  = LL (44,  ISO8583_FORMAT_ALPHA,   25),
    [45]  = LL (45,  ISO8583_FORMAT_ALPHA,   76),
    [46]  = LLL(46,  ISO8583_FORMAT_ALPHA,  999),
    [47]  = LLL(47,  ISO8583_FORMAT_ALPHA,  999),
    [48]  = LLL(48,  ISO8583_FORMAT_ALPHA,  999),
    [49]  = FIX(49,  ISO8583_FORMAT_NUMERIC,  3),
    [50]  = FIX(50,  ISO8583_FORMAT_NUMERIC,  3),
    [51]  = FIX(51,  ISO8583_FORMAT_NUMERIC,  3),
    [52]  = FIX(52,  ISO8583_FORMAT_BINARY,  16),
    [53]  = FIX(53,  ISO8583_FORMAT_NUMERIC, 16),
    [54]  = LLL(54,  ISO8583_FORMAT_ALPHA,  120),
    [55]  = LLL(55,  ISO8583_FORMAT_ALPHA,  999),
    [56]  = LLL(56,  ISO8583_FORMAT_ALPHA,  999),
    [57]  = LLL(57,  ISO8583_FORMAT_ALPHA,  999),
    [58]  = LLL(58,  ISO8583_FORMAT_ALPHA,  999),
    [59]  = LLL(59,  ISO8583_FORMAT_ALPHA,  999),
    [60]  = LLL(60,  ISO8583_FORMAT_ALPHA,  999),
    [61]  = LLL(61,  ISO8583_FORMAT_ALPHA,  999),
    [62]  = LLL(62,  ISO8583_FORMAT_ALPHA,  999),
    [63]  = LLL(63,  ISO8583_FORMAT_ALPHA,  999),
    [64]  = FIX(64,  ISO8583_FORMAT_BINARY,  16),
    [65]  = FIX(65,  ISO8583_FORMAT_BINARY,   2),
    [66]  = FIX(66,  ISO8583_FORMAT_NUMERIC,  1),
    [67]  = FIX(67,  ISO8583_FORMAT_NUMERIC,  2),
    [68]  = FIX(68,  ISO8583_FORMAT_NUMERIC,  3),
    [69]  = FIX(69,  ISO8583_FORMAT_NUMERIC,  3),
    [70]  = FIX(70,  ISO8583_FORMAT_NUMERIC,  3),
    [71]  = FIX(71,  ISO8583_FORMAT_NUMERIC,  4),
    [72]  = FIX(72,  ISO8583_FORMAT_NUMERIC,  4),
    [73]  = FIX(73,  ISO8583_FORMAT_NUMERIC,  6),
    [74]  = FIX(74,  ISO8583_FORMAT_NUMERIC, 10),
    [75]  = FIX(75,  ISO8583_FORMAT_NUMERIC, 10),
    [76]  = FIX(76,  ISO8583_FORMAT_NUMERIC, 10),
    [77]  = FIX(77,  ISO8583_FORMAT_NUMERIC, 10),
    [78]  = FIX(78,  ISO8583_FORMAT_NUMERIC, 10),
    [79]  = FIX(79,  ISO8583_FORMAT_NUMERIC, 10),
    [80]  = FIX(80,  ISO8583_FORMAT_NUMERIC, 10),
    [81]  = FIX(81,  ISO8583_FORMAT_NUMERIC, 10),
    [82]  = FIX(82,  ISO8583_FORMAT_NUMERIC, 12),
    [83]  = FIX(83,  ISO8583_FORMAT_NUMERIC, 12),
    [84]  = FIX(84,  ISO8583_FORMAT_NUMERIC, 12),
    [85]  = FIX(85,  ISO8583_FORMAT_NUMERIC, 12),
    [86]  = FIX(86,  ISO8583_FORMAT_NUMERIC, 16),
    [87]  = FIX(87,  ISO8583_FORMAT_NUMERIC, 16),
    [88]  = FIX(88,  ISO8583_FORMAT_NUMERIC, 16),
    [89]  = FIX(89,  ISO8583_FORMAT_NUMERIC, 16),
    [90]  = FIX(90,  ISO8583_FORMAT_NUMERIC, 42),
    [91]  = FIX(91,  ISO8583_FORMAT_ALPHA,    1),
    [92]  = FIX(92,  ISO8583_FORMAT_ALPHA,    2),
    [93]  = FIX(93,  ISO8583_FORMAT_ALPHA,    5),
    [94]  = FIX(94,  ISO8583_FORMAT_ALPHA,    7),
    [95]  = FIX(95,  ISO8583_FORMAT_ALPHA,   42),
    [96]  = FIX(96,  ISO8583_FORMAT_BINARY,  16),
    [97]  = FIX(97,  ISO8583_FORMAT_ALPHA,   16),
    [98]  = FIX(98,  ISO8583_FORMAT_ALPHA,   25),
    [99]  = LL (99,  ISO8583_FORMAT_NUMERIC, 11),
    [100] = LL (100, ISO8583_FORMAT_NUMERIC, 11),
    [101] = LL (101, ISO8583_FORMAT_ALPHA,   17),
    [102] = LL (102, ISO8583_FORMAT_ALPHA,   28),
    [103] = LL (103, ISO8583_FORMAT_ALPHA,   28),
    [104] = LLL(104, ISO8583_FORMAT_ALPHA,  100),
    [105] = LLL(105, ISO8583_FORMAT_ALPHA,  999),
    [106] = LLL(106, ISO8583_FORMAT_ALPHA,  999),
    [107] = LLL(107, ISO8583_FORMAT_ALPHA,  999),
    [108] = LLL(108, ISO8583_FORMAT_ALPHA,  999),
    [109] = LLL(109, ISO8583_FORMAT_ALPHA,  999),
    [110] = LLL(110, ISO8583_FORMAT_ALPHA,  999),
    [111] = LLL(111, ISO8583_FORMAT_ALPHA,  999),
    [112] = LLL(112, ISO8583_FORMAT_ALPHA,  999),
    [113] = LLL(113, ISO8583_FORMAT_ALPHA,  999),
    [114] = LLL(114, ISO8583_FORMAT_ALPHA,  999),
    [115] = LLL(115, ISO8583_FORMAT_ALPHA,  999),
    [116] = LLL(116, ISO8583_FORMAT_ALPHA,  999),
    [117] = LLL(117, ISO8583_FORMAT_ALPHA,  999),
    [118] = LLL(118, ISO8583_FORMAT_ALPHA,  999),
    [119] = LLL(119, ISO8583_FORMAT_ALPHA,  999),
    [120] = LLL(120, ISO8583_FORMAT_ALPHA,  999),
    [121] = LLL(121, ISO8583_FORMAT_ALPHA,  999),
    [122] = LLL(122, ISO8583_FORMAT_ALPHA,  999),
    [123] = LLL(123, ISO8583_FORMAT_ALPHA,  999),
    [124] = LLL(124, ISO8583_FORMAT_ALPHA,  999),
    [125] = LLL(125, ISO8583_FORMAT_ALPHA,  999),
    [126] = LLL(126, ISO8583_FORMAT_ALPHA,  999),
    [127] = LLL(127, ISO8583_FORMAT_ALPHA,  999),
    [128] = FIX(128, ISO8583_FORMAT_BINARY,  16)
};

#undef FIX
#undef LL
#undef LLL

const ISO8583FieldSpec *iso8583_field_spec(int field_number) {
    if (field_number < 1 || field_number > ISO8583_MAX_BITMAP_FIELDS) {
        return NULL;
    }
    return &kFieldSpecs[field_number];
}

const char *iso8583_error_string(int code) {
    switch (code) {
        case ISO8583_OK:                    return "OK";
        case ISO8583_ERR_INVALID_ARGUMENT:  return "Invalid argument";
        case ISO8583_ERR_TOO_SHORT:         return "Message is too short";
        case ISO8583_ERR_INVALID_MTI:       return "MTI must be 4 numeric digits";
        case ISO8583_ERR_INVALID_BITMAP:    return "Primary bitmap is invalid";
        case ISO8583_ERR_INVALID_SECONDARY: return "Secondary bitmap is invalid";
        case ISO8583_ERR_UNSUPPORTED_FIELD: return "Unsupported data element";
        case ISO8583_ERR_TRUNCATED:         return "Field data is truncated";
        case ISO8583_ERR_INVALID_FIELD:     return "Field value has invalid format";
        case ISO8583_ERR_TRAILING_DATA:     return "Trailing bytes after last field";
        case ISO8583_ERR_MISSING_FIELD:     return "Missing mandatory field (DE3/DE4/DE11)";
        case ISO8583_ERR_BUFFER_TOO_SMALL:  return "Output buffer is too small";
        case ISO8583_ERR_INVALID_LENGTH:    return "Field length does not match specification";
        case ISO8583_ERR_DUPLICATE_FIELD:   return "Duplicate data element";
        case ISO8583_ERR_TOO_MANY_FIELDS:   return "Too many data elements";
        default:                            return "Unknown error";
    }
}

static int is_hex_string(const char *text, size_t length) {
    for (size_t i = 0; i < length; i++) {
        if (!isxdigit((unsigned char) text[i])) {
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

static int validate_field_value(
    const char *buffer,
    size_t length,
    ISO8583FieldFormat format
) {
    for (size_t i = 0; i < length; i++) {
        unsigned char ch = (unsigned char) buffer[i];

        switch (format) {
            case ISO8583_FORMAT_NUMERIC:
                if (!isdigit(ch)) {
                    return 0;
                }
                break;

            case ISO8583_FORMAT_BINARY:
                if (!isxdigit(ch)) {
                    return 0;
                }
                break;

            case ISO8583_FORMAT_ALPHA:
            default:
                if (ch < 0x20 || ch > 0x7E) {
                    return 0;
                }
                break;
        }
    }

    return 1;
}

static int parse_field(
    const char *input,
    size_t input_length,
    size_t *offset,
    const ISO8583FieldSpec *spec,
    ISO8583FieldRef *reference
) {
    size_t field_length = 0;

    if (spec->length_type == ISO8583_LENGTH_FIXED) {

        field_length = (size_t) spec->length;

    } else {

        size_t prefix_digits = (size_t) spec->length_type;

        if (*offset + prefix_digits > input_length) {
            return ISO8583_ERR_TRUNCATED;
        }

        for (size_t i = 0; i < prefix_digits; i++) {
            char ch = input[*offset + i];

            if (!isdigit((unsigned char) ch)) {
                return ISO8583_ERR_INVALID_FIELD;
            }

            field_length = (field_length * 10) + (size_t)(ch - '0');
        }

        if (field_length > (size_t) spec->length) {
            return ISO8583_ERR_TRUNCATED;
        }

        *offset += prefix_digits;
    }

    if (*offset + field_length > input_length) {
        return ISO8583_ERR_TRUNCATED;
    }

    if (!validate_field_value(input + *offset, field_length, spec->format)) {
        return ISO8583_ERR_INVALID_FIELD;
    }

    reference->field_number = spec->field_number;
    reference->offset = *offset;
    reference->length = field_length;

    *offset += field_length;

    return ISO8583_OK;
}

int iso8583_parse(
    const char *input,
    size_t input_length,
    ISO8583Message *output
) {
    if (input == NULL || output == NULL) {
        return ISO8583_ERR_INVALID_ARGUMENT;
    }

    if (input_length < 20) {
        return ISO8583_ERR_TOO_SHORT;
    }

    memset(output, 0, sizeof(*output));

    /* MTI: four numeric ASCII characters */
    for (size_t i = 0; i < 4; i++) {
        if (!isdigit((unsigned char) input[i])) {
            return ISO8583_ERR_INVALID_MTI;
        }
    }

    memcpy(output->mti, input, 4);
    output->mti[4] = '\0';

    /* Primary bitmap: 16 hexadecimal ASCII characters */
    const char *primary_bitmap = input + 4;

    if (!is_hex_string(primary_bitmap, 16)) {
        return ISO8583_ERR_INVALID_BITMAP;
    }

    memcpy(output->primary_bitmap, primary_bitmap, 16);
    output->primary_bitmap[16] = '\0';

    size_t offset = 20;
    const char *secondary_bitmap = NULL;
    int max_field = 64;

    /* Optional secondary bitmap when bit 1 is set */
    if (bitmap_has_field(primary_bitmap, 1)) {

        if (input_length < 36) {
            return ISO8583_ERR_INVALID_SECONDARY;
        }

        secondary_bitmap = input + 20;

        if (!is_hex_string(secondary_bitmap, 16)) {
            return ISO8583_ERR_INVALID_SECONDARY;
        }

        memcpy(output->secondary_bitmap, secondary_bitmap, 16);
        output->secondary_bitmap[16] = '\0';
        output->has_secondary_bitmap = 1;
        offset = 36;
        max_field = 128;
    }

    for (int field = 2; field <= max_field; field++) {

        int present;

        if (field <= 64) {
            present = bitmap_has_field(primary_bitmap, field);
        } else {
            present = output->has_secondary_bitmap &&
                bitmap_has_field(secondary_bitmap, field - 64);
        }

        if (!present) {
            continue;
        }

        const ISO8583FieldSpec *spec = iso8583_field_spec(field);

        if (spec == NULL) {
            return ISO8583_ERR_UNSUPPORTED_FIELD;
        }

        if (output->field_count >= ISO8583_MAX_FIELDS) {
            return ISO8583_ERR_TOO_MANY_FIELDS;
        }

        int rc = parse_field(
            input,
            input_length,
            &offset,
            spec,
            &output->fields[output->field_count]
        );

        if (rc != ISO8583_OK) {
            return rc;
        }

        output->field_count++;
    }

    /* Reject trailing bytes. */
    if (offset != input_length) {
        return ISO8583_ERR_TRAILING_DATA;
    }

    /* Financial messages (MTI 02xx) require DE3, DE4 and DE11. */
    if (output->mti[0] == '0' && output->mti[1] == '2') {

        int has_de3 = 0;
        int has_de4 = 0;
        int has_de11 = 0;

        for (int i = 0; i < output->field_count; i++) {
            int n = output->fields[i].field_number;
            if (n == 3)  has_de3 = 1;
            if (n == 4)  has_de4 = 1;
            if (n == 11) has_de11 = 1;
        }

        if (!has_de3 || !has_de4 || !has_de11) {
            return ISO8583_ERR_MISSING_FIELD;
        }
    }

    return ISO8583_OK;
}

static void set_bitmap_bit(unsigned char bitmap[8], int bit1based) {
    int zeroBased = bit1based - 1;
    int byteIndex = zeroBased / 8;
    int bitIndex = zeroBased % 8;
    bitmap[byteIndex] |= (unsigned char)(0x80 >> bitIndex);
}

static size_t write_bitmap_hex(
    const unsigned char bitmap[8],
    char *output,
    size_t offset
) {
    static const char hex[] = "0123456789ABCDEF";

    for (int i = 0; i < 8; i++) {
        output[offset++] = hex[(bitmap[i] >> 4) & 0x0F];
        output[offset++] = hex[bitmap[i] & 0x0F];
    }

    return offset;
}

static size_t write_decimal_prefix(
    size_t value,
    int digits,
    char *output,
    size_t offset
) {
    for (int i = digits - 1; i >= 0; i--) {
        output[offset + (size_t) i] = (char)('0' + (value % 10));
        value /= 10;
    }
    return offset + (size_t) digits;
}

int iso8583_encode(
    const char *mti,
    const ISO8583EncodeField *fields,
    size_t field_count,
    char *output,
    size_t output_size,
    size_t *output_length
) {
    if (mti == NULL || fields == NULL || output == NULL ||
        output_length == NULL) {
        return ISO8583_ERR_INVALID_ARGUMENT;
    }

    if (field_count > ISO8583_MAX_FIELDS - 1) {
        return ISO8583_ERR_TOO_MANY_FIELDS;
    }

    for (size_t i = 0; i < 4; i++) {
        if (!isdigit((unsigned char) mti[i])) {
            return ISO8583_ERR_INVALID_MTI;
        }
    }

    /* Validate fields and compute the required buffer size. */
    const ISO8583EncodeField *ordered[ISO8583_MAX_FIELDS];
    size_t ordered_count = 0;
    size_t required = 4 + 16; /* MTI + primary bitmap */
    int has_secondary = 0;
    int seen[ISO8583_MAX_FIELDS + 1] = {0};

    for (size_t i = 0; i < field_count; i++) {

        int field_number = fields[i].field_number;

        if (field_number < 2 || field_number > ISO8583_MAX_BITMAP_FIELDS) {
            return ISO8583_ERR_UNSUPPORTED_FIELD;
        }

        if (seen[field_number]) {
            return ISO8583_ERR_DUPLICATE_FIELD;
        }

        seen[field_number] = 1;

        const ISO8583FieldSpec *spec = iso8583_field_spec(field_number);

        if (spec == NULL) {
            return ISO8583_ERR_UNSUPPORTED_FIELD;
        }

        if (fields[i].length > 0 && fields[i].value == NULL) {
            return ISO8583_ERR_INVALID_ARGUMENT;
        }

        if (spec->length_type == ISO8583_LENGTH_FIXED) {
            if (fields[i].length != (size_t) spec->length) {
                return ISO8583_ERR_INVALID_LENGTH;
            }
        } else if (fields[i].length > (size_t) spec->length) {
            return ISO8583_ERR_INVALID_LENGTH;
        }

        if (!validate_field_value(fields[i].value, fields[i].length, spec->format)) {
            return ISO8583_ERR_INVALID_FIELD;
        }

        if (field_number > 64) {
            has_secondary = 1;
        }

        required += fields[i].length + (size_t) spec->length_type;

        /* Insertion sort by ascending field number. */
        size_t position = ordered_count;

        while (position > 0 &&
               ordered[position - 1]->field_number > field_number) {
            ordered[position] = ordered[position - 1];
            position--;
        }

        ordered[position] = &fields[i];
        ordered_count++;
    }

    if (has_secondary) {
        required += 16;
    }

    if (output_size <= required) {
        return ISO8583_ERR_BUFFER_TOO_SMALL;
    }

    unsigned char primary_bitmap[8] = {0};
    unsigned char secondary_bitmap[8] = {0};

    for (size_t i = 0; i < ordered_count; i++) {
        int field_number = ordered[i]->field_number;

        if (field_number <= 64) {
            set_bitmap_bit(primary_bitmap, field_number);
        } else {
            set_bitmap_bit(secondary_bitmap, field_number - 64);
        }
    }

    if (has_secondary) {
        set_bitmap_bit(primary_bitmap, 1);
    }

    size_t offset = 0;

    memcpy(output, mti, 4);
    offset += 4;

    offset = write_bitmap_hex(primary_bitmap, output, offset);

    if (has_secondary) {
        offset = write_bitmap_hex(secondary_bitmap, output, offset);
    }

    for (size_t i = 0; i < ordered_count; i++) {

        const ISO8583EncodeField *field = ordered[i];
        const ISO8583FieldSpec *spec =
            iso8583_field_spec(field->field_number);

        if (spec->length_type != ISO8583_LENGTH_FIXED) {
            offset = write_decimal_prefix(
                field->length,
                spec->length_type,
                output,
                offset
            );
        }

        if (field->length > 0) {
            memcpy(output + offset, field->value, field->length);
            offset += field->length;
        }
    }

    output[offset] = '\0';
    *output_length = offset;

    return ISO8583_OK;
}
