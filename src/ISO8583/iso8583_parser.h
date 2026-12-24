#ifndef ISO8583_PARSER_H
#define ISO8583_PARSER_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char mti[5];
    char bitmap[17];
    char secondary_bitmap[17];
    int has_secondary_bitmap;

    char de2[20];
    char de3[7];
    char de4[13];
    char de11[7];
    char de18[5];
    char de22[4];
    char de25[3];
    char de37[13];
    char de38[7];
    char de39[3];
    char de41[9];
    char de42[16];
    char de43[41];
    char de49[4];
    char de54[121];
    char de102[29];

    int has_de2;
    int has_de3;
    int has_de4;
    int has_de11;
    int has_de18;
    int has_de22;
    int has_de25;
    int has_de37;
    int has_de38;
    int has_de39;
    int has_de41;
    int has_de42;
    int has_de43;
    int has_de49;
    int has_de54;
    int has_de102;
} ISO8583Message;

/*
 * Parses an ASCII ISO 8583 message:
 * MTI (4 chars) + primary bitmap (16 hex chars)
 * + optional secondary bitmap (16 hex chars when bit 1 is set)
 * + supported data elements in bitmap order.
 *
 * Returns 0 on success, non-zero on error.
 */
int iso8583_parse(
    const char *input,
    size_t input_length,
    ISO8583Message *output
);

#ifdef __cplusplus
}
#endif

#endif
