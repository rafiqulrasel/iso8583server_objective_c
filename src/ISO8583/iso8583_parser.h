#ifndef ISO8583_PARSER_H
#define ISO8583_PARSER_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define ISO8583_MAX_FIELDS 128
#define ISO8583_MAX_BITMAP_FIELDS 128

/* Return codes */
#define ISO8583_OK                         0
#define ISO8583_ERR_INVALID_ARGUMENT      -1
#define ISO8583_ERR_TOO_SHORT             -2
#define ISO8583_ERR_INVALID_MTI           -3
#define ISO8583_ERR_INVALID_BITMAP        -4
#define ISO8583_ERR_INVALID_SECONDARY     -5
#define ISO8583_ERR_UNSUPPORTED_FIELD     -6
#define ISO8583_ERR_TRUNCATED             -7
#define ISO8583_ERR_INVALID_FIELD         -8
#define ISO8583_ERR_TRAILING_DATA         -9
#define ISO8583_ERR_MISSING_FIELD        -10
#define ISO8583_ERR_BUFFER_TOO_SMALL     -11
#define ISO8583_ERR_INVALID_LENGTH       -12
#define ISO8583_ERR_DUPLICATE_FIELD      -13
#define ISO8583_ERR_TOO_MANY_FIELDS      -14

typedef enum {
    ISO8583_FORMAT_NUMERIC = 0, /* n  - digits only */
    ISO8583_FORMAT_ALPHA   = 1, /* a / an / ans / z / x+n - printable ASCII */
    ISO8583_FORMAT_BINARY  = 2  /* b  - hex encoded in this ASCII representation */
} ISO8583FieldFormat;

typedef enum {
    ISO8583_LENGTH_FIXED = 0, /* no length prefix */
    ISO8583_LENGTH_LL    = 2, /* two decimal digits */
    ISO8583_LENGTH_LLL   = 3  /* three decimal digits */
} ISO8583LengthType;

typedef struct {
    int field_number;            /* 1..128 */
    ISO8583FieldFormat format;
    ISO8583LengthType length_type;
    int length;                  /* fixed length or maximum length */
} ISO8583FieldSpec;

/* A data element located inside the caller's input buffer. */
typedef struct {
    int field_number;
    size_t offset;
    size_t length;
} ISO8583FieldRef;

typedef struct {
    char mti[5];
    char primary_bitmap[17];
    char secondary_bitmap[17];
    int has_secondary_bitmap;
    ISO8583FieldRef fields[ISO8583_MAX_FIELDS];
    int field_count;
} ISO8583Message;

/* Field spec for a data element, or NULL if the field number is out of range. */
const ISO8583FieldSpec *iso8583_field_spec(int field_number);

/* Human readable text for a return code. */
const char *iso8583_error_string(int code);

/*
 * Parses an ASCII ISO 8583 message:
 * MTI (4 digits) + primary bitmap (16 hex chars)
 * + optional secondary bitmap (16 hex chars when bit 1 is set)
 * + supported data elements in bitmap order.
 *
 * All data elements DE2..DE128 defined by the spec table are supported.
 * For MTI 02xx (financial), DE3, DE4 and DE11 are mandatory.
 *
 * Returns ISO8583_OK on success, a negative code on error.
 */
int iso8583_parse(
    const char *input,
    size_t input_length,
    ISO8583Message *output
);

typedef struct {
    int field_number;
    const char *value;
    size_t length;
} ISO8583EncodeField;

/*
 * Encodes data elements into an ASCII ISO 8583 message.
 *
 * Fields are emitted in ascending data element order. Variable length
 * fields receive the length prefix required by the spec table. Bitmaps
 * are generated from the supplied fields; a secondary bitmap is added
 * automatically when any field above 64 is present.
 *
 * Returns ISO8583_OK on success, a negative code on error. On success
 * *output_length receives the message length (without a NUL terminator).
 */
int iso8583_encode(
    const char *mti,
    const ISO8583EncodeField *fields,
    size_t field_count,
    char *output,
    size_t output_size,
    size_t *output_length
);

#ifdef __cplusplus
}
#endif

#endif
