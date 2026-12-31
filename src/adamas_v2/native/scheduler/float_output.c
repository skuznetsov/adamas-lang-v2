/* Shortest round-tripping decimal output for finite IEEE binary64 values.
 *
 * The caller includes float_math.c earlier in this translation unit. The
 * Dragon4 digit loop keeps the exact value and its rounding margins as
 * integers, so it does not depend on the host floating-point environment.
 */

static void ad_float_scaled_value(uint64_t significand, int binary_exponent,
                                  int decimal_exponent, int asymmetric_lower,
                                  ad_big *value, ad_big *denominator,
                                  ad_big *lower, ad_big *upper)
{
    int binary_scale = binary_exponent - 2;

    ad_big_set(value, significand << 2);
    ad_big_set(lower, asymmetric_lower ? 1 : 2);
    ad_big_set(upper, 2);
    ad_big_set(denominator, 1);
    if (binary_scale >= 0) {
        ad_big_shift(value, binary_scale);
        ad_big_shift(lower, binary_scale);
        ad_big_shift(upper, binary_scale);
    } else {
        ad_big_shift(denominator, -binary_scale);
    }

    if (decimal_exponent >= 0) {
        for (int i = 0; i < decimal_exponent; ++i)
            ad_big_mul(denominator, 10, 0);
    } else {
        for (int i = 0; i < -decimal_exponent; ++i) {
            ad_big_mul(value, 10, 0);
            ad_big_mul(lower, 10, 0);
            ad_big_mul(upper, 10, 0);
        }
    }
}

static int ad_float_append(uint8_t *dst, int *length, uint8_t byte)
{
    if (*length >= 24) return 0;
    ((volatile uint8_t *)dst)[*length] = byte;
    ++*length;
    return 1;
}

static int ad_float_text(uint64_t bits, uint8_t *dst)
{
    uint64_t fraction = bits & 0x000fffffffffffffULL;
    uint64_t exponent_bits = (bits >> 52) & 0x7ffULL;
    uint64_t significand;
    int binary_exponent;
    int negative = (int)(bits >> 63);
    int length = 0;

    if (exponent_bits == 0x7ffULL) return 0;
    if (exponent_bits == 0 && fraction == 0) {
        if (!ad_float_append(dst, &length, '0') ||
            !ad_float_append(dst, &length, '.') ||
            !ad_float_append(dst, &length, '0')) return 0;
        return length;
    }

    if (negative && !ad_float_append(dst, &length, '-')) return 0;
    if (exponent_bits == 0) {
        significand = fraction;
        binary_exponent = -1074;
    } else {
        significand = (1ULL << 52) | fraction;
        binary_exponent = (int)exponent_bits - 1075;
    }

    int significand_bits = 0;
    for (uint64_t scan = significand; scan; scan >>= 1)
        ++significand_bits;
    int binary_order = binary_exponent + significand_bits - 1;

    /* floor(binary_order * log10(2)), followed by exact correction. */
    int scaled_order = binary_order * 78913;
    int decimal_exponent = scaled_order / 262144;
    if (scaled_order < 0 && scaled_order % 262144) --decimal_exponent;

    int asymmetric_lower = exponent_bits > 1 && fraction == 0;
    ad_big value;
    ad_big denominator;
    ad_big lower;
    ad_big upper;
    ad_float_scaled_value(significand, binary_exponent, decimal_exponent,
                          asymmetric_lower, &value, &denominator, &lower, &upper);

    if (ad_big_cmp(&value, &denominator) < 0) {
        --decimal_exponent;
        ad_float_scaled_value(significand, binary_exponent, decimal_exponent,
                              asymmetric_lower, &value, &denominator, &lower, &upper);
    } else {
        ad_big ten_denominator;
        ad_big_copy(&ten_denominator, &denominator);
        ad_big_mul(&ten_denominator, 10, 0);
        if (ad_big_cmp(&value, &ten_denominator) >= 0) {
            ++decimal_exponent;
            ad_float_scaled_value(significand, binary_exponent, decimal_exponent,
                                  asymmetric_lower, &value, &denominator, &lower, &upper);
        }
    }

    uint8_t digits[17];
    int digit_count = 0;
    int binary_even = (significand & 1) == 0;
    for (;;) {
        int digit = 0;
        while (ad_big_cmp(&value, &denominator) >= 0) {
            ad_big_sub(&value, &denominator);
            if (++digit > 9) return 0;
        }
        if (!digit_count && !digit) return 0;
        digits[digit_count++] = (uint8_t)('0' + digit);

        ad_big distance_up;
        ad_big_copy(&distance_up, &denominator);
        ad_big_sub(&distance_up, &value);

        int lower_cmp = ad_big_cmp(&value, &lower);
        int upper_cmp = ad_big_cmp(&distance_up, &upper);
        int can_round_down = lower_cmp < 0 || (lower_cmp == 0 && binary_even);
        int can_round_up = upper_cmp < 0 || (upper_cmp == 0 && binary_even);

        if (can_round_down || can_round_up) {
            int nearest = ad_big_cmp(&value, &distance_up);
            if (can_round_up && (!can_round_down || nearest > 0 || (nearest == 0 && (digit & 1)))) {
                /* A multi-digit carry would end in zero. That shorter
                 * candidate was already tested at the previous digit. */
                if (digit == 9) {
                    if (digit_count != 1) return 0;
                    digits[0] = '1';
                    ++decimal_exponent;
                } else ++digits[digit_count - 1];
            }
            break;
        }
        if (digit_count == 17) return 0;
        ad_big_mul(&value, 10, 0);
        ad_big_mul(&lower, 10, 0);
        ad_big_mul(&upper, 10, 0);
    }

    int point_position = decimal_exponent + 1;
    int result_exponent = point_position - digit_count;
    int scientific = point_position < -3 || point_position > 15;
    int point = scientific ? 1 : point_position;
    int consumed = 0;

    if (result_exponent > 0 && !scientific) {
        for (int i = 0; i < digit_count; ++i)
            if (!ad_float_append(dst, &length, digits[i])) return 0;
        for (int i = 0; i < result_exponent; ++i)
            if (!ad_float_append(dst, &length, '0')) return 0;
        consumed = digit_count;
    } else if (point > 0) {
        if (point > digit_count) return 0;
        for (int i = 0; i < point; ++i)
            if (!ad_float_append(dst, &length, digits[i])) return 0;
        consumed = point;
    } else {
        if (!ad_float_append(dst, &length, '0')) return 0;
    }

    if (!ad_float_append(dst, &length, '.')) return 0;
    for (int i = 0; i < -point; ++i)
        if (!ad_float_append(dst, &length, '0')) return 0;
    for (int i = consumed; i < digit_count; ++i)
        if (!ad_float_append(dst, &length, digits[i])) return 0;
    if (consumed == digit_count)
        if (!ad_float_append(dst, &length, '0')) return 0;

    if (scientific) {
        int scientific_exponent = point_position - 1;
        unsigned magnitude;
        unsigned exponent_digits[3];
        int exponent_length = 0;
        if (!ad_float_append(dst, &length, 'e')) return 0;
        if (scientific_exponent < 0) {
            if (!ad_float_append(dst, &length, '-')) return 0;
            magnitude = (unsigned)(-scientific_exponent);
        } else {
            if (!ad_float_append(dst, &length, '+')) return 0;
            magnitude = (unsigned)scientific_exponent;
        }
        do {
            exponent_digits[exponent_length++] = magnitude % 10;
            magnitude /= 10;
        } while (magnitude && exponent_length < 3);
        while (exponent_length > 0) {
            --exponent_length;
            if (!ad_float_append(dst, &length,
                                 (uint8_t)('0' + exponent_digits[exponent_length]))) return 0;
        }
    }

    return length;
}
