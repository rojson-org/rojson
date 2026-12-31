#include "internal.h"

#include <float.h>
#include <math.h>

static const double POWERS[MAX_SCALE + 1] = {1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9};

#if defined(FLT_EVAL_METHOD) && FLT_EVAL_METHOD == 0

double divide_by_power(int64_t value, unsigned scale)
{
    return (double)value / POWERS[scale];
}

#else

double divide_by_power(int64_t value, unsigned scale)
{
    if (scale == 0 || value == 0) {
        return (double)value;
    }
    uint64_t divisor = 1;
    for (unsigned i = 0; i < scale; i++) {
        divisor *= 10;
    }
    uint64_t x = value < 0 ? (uint64_t)0 - (uint64_t)value : (uint64_t)value;
    int exponent = 0;
    while (x < UINT64_C(1) << 63) {
        x <<= 1;
        exponent--;
    }
    uint64_t high = x / divisor;
    uint64_t rest = x % divisor << 32;
    uint64_t low = rest / divisor;
    bool sticky = rest % divisor != 0;
    while (high < UINT64_C(1) << 63) {
        low <<= 1;
        high = high << 1 | (low >> 32 & 1);
        exponent--;
    }
    sticky = sticky || (low & UINT32_MAX) != 0 || (high & 0x3ff) != 0;
    uint64_t mantissa = high >> 11;
    bool half = (high >> 10 & 1) != 0;
    if (half && (sticky || (mantissa & 1) != 0)) {
        mantissa++;
    }
    double result = ldexp((double)mantissa, exponent + 11);
    return value < 0 ? -result : result;
}

#endif

bool scale_decimals(const double *values, size_t count, int64_t *out, unsigned *scale)
{
    for (unsigned e = 0; e <= MAX_SCALE; e++) {
        double power = POWERS[e];
        size_t i = 0;
        for (; i < count; i++) {
            double x = values[i];
            double y = x * power;
            if (!(y > -(double)DECIMAL_LIMIT && y < (double)DECIMAL_LIMIT)) {
                return false;
            }
            int64_t rounded = (int64_t)(y < 0 ? y - 0.5 : y + 0.5);
            if (rounded <= -DECIMAL_LIMIT || rounded >= DECIMAL_LIMIT || (rounded == 0 && signbit(x))) {
                return false;
            }
            double back = divide_by_power(rounded, e);
            if (memcmp(&back, &x, sizeof x) != 0) {
                break;
            }
            out[i] = rounded;
        }
        if (i == count) {
            *scale = e;
            return true;
        }
    }
    return false;
}
