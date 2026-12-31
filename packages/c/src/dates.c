#include "internal.h"

enum {
    KIND_DAYS,
    KIND_SECONDS,
    KIND_MILLISECONDS,
    KIND_MICROSECONDS,
    KIND_MASK = 3,
    WITH_SPACE = 4,
    OMITS_ZERO = 8,
    DAY_SIZE = 10,
    SECOND_SIZE = 19
};

#define FIRST_DAY INT64_C(-719162)
#define LAST_DAY INT64_C(2932896)

static const int64_t UNITS_PER_DAY[4] = {1, INT64_C(86400), INT64_C(86400000), INT64_C(86400000000)};
static const int64_t UNITS_PER_SECOND[4] = {1, 1, 1000, 1000000};

static bool read_digits(const char *text, size_t count, int64_t *out)
{
    int64_t x = 0;
    for (size_t i = 0; i < count; i++) {
        if (text[i] < '0' || text[i] > '9') {
            return false;
        }
        x = x * 10 + (text[i] - '0');
    }
    *out = x;
    return true;
}

static void write_digits(char *out, size_t count, int64_t x)
{
    while (count > 0) {
        out[--count] = (char)('0' + x % 10);
        x /= 10;
    }
}

static int64_t days_in_month(int64_t year, int64_t month)
{
    static const uint8_t days[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
    return month == 2 && leap ? 29 : days[month - 1];
}

static bool parse_day(const char *text, int64_t *out)
{
    int64_t year;
    int64_t month;
    int64_t day;
    if (!read_digits(text, 4, &year) || text[4] != '-' || !read_digits(text + 5, 2, &month) || text[7] != '-' ||
        !read_digits(text + 8, 2, &day)) {
        return false;
    }
    if (year < 1 || month < 1 || month > 12 || day < 1 || day > days_in_month(year, month)) {
        return false;
    }
    int64_t shifted_year = month <= 2 ? year - 1 : year;
    int64_t era = shifted_year / 400;
    int64_t year_of_era = shifted_year - era * 400;
    int64_t day_of_year = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1;
    int64_t day_of_era = year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year;
    *out = era * 146097 + day_of_era - 719468;
    return true;
}

static void format_day(int64_t day, char *out)
{
    int64_t shifted = day + 719468;
    int64_t era = shifted / 146097;
    int64_t day_of_era = shifted - era * 146097;
    int64_t year_of_era = (day_of_era - day_of_era / 1460 + day_of_era / 36524 - day_of_era / 146096) / 365;
    int64_t day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    int64_t shifted_month = (5 * day_of_year + 2) / 153;
    int64_t month = shifted_month < 10 ? shifted_month + 3 : shifted_month - 9;
    write_digits(out, 4, year_of_era + era * 400 + (month <= 2 ? 1 : 0));
    out[4] = '-';
    write_digits(out + 5, 2, month);
    out[7] = '-';
    write_digits(out + 8, 2, day_of_year - (153 * shifted_month + 2) / 5 + 1);
}

static bool suffix_is_valid(const char *suffix, size_t size)
{
    int64_t ignored;
    if (size == 0) {
        return true;
    }
    if (size == 1) {
        return suffix[0] == 'Z';
    }
    return size == 6 && (suffix[0] == '+' || suffix[0] == '-') && read_digits(suffix + 1, 2, &ignored) &&
           suffix[3] == ':' && read_digits(suffix + 4, 2, &ignored);
}

bool date_format_is_valid(const date_format *format)
{
    const unsigned valid_codes = 0xccef;
    if (format->code > 15 || (valid_codes >> format->code & 1) == 0) {
        return false;
    }
    if (format->code == KIND_DAYS && format->suffix_size != 0) {
        return false;
    }
    return suffix_is_valid(format->suffix, format->suffix_size);
}

bool date_in_range(int64_t value, unsigned code)
{
    int64_t units = UNITS_PER_DAY[code & KIND_MASK];
    return value >= FIRST_DAY * units && value < (LAST_DAY + 1) * units;
}

size_t date_to_text(int64_t value, const date_format *format, date_cache *cache, char *out)
{
    unsigned kind = format->code & KIND_MASK;
    int64_t units = UNITS_PER_DAY[kind];
    int64_t day = value / units;
    int64_t rest = value % units;
    if (rest < 0) {
        rest += units;
        day--;
    }
    if (day != cache->day) {
        format_day(day, cache->text);
        cache->day = day;
    }
    memcpy(out, cache->text, DAY_SIZE);
    if (kind == KIND_DAYS) {
        return DAY_SIZE;
    }
    int64_t per_second = UNITS_PER_SECOND[kind];
    int64_t second = rest / per_second;
    int64_t fraction = rest % per_second;
    out[10] = (format->code & WITH_SPACE) != 0 ? ' ' : 'T';
    write_digits(out + 11, 2, second / 3600);
    out[13] = ':';
    write_digits(out + 14, 2, second / 60 % 60);
    out[16] = ':';
    write_digits(out + 17, 2, second % 60);
    size_t size = SECOND_SIZE;
    if (kind > KIND_SECONDS && (fraction != 0 || (format->code & OMITS_ZERO) == 0)) {
        size_t digits = kind == KIND_MILLISECONDS ? 3 : 6;
        out[size++] = '.';
        write_digits(out + size, digits, fraction);
        size += digits;
    }
    memcpy(out + size, format->suffix, format->suffix_size);
    return size + format->suffix_size;
}

static bool parse_days(const text_ref *texts, size_t count, int64_t *out, date_format *format)
{
    for (size_t i = 0; i < count; i++) {
        if (texts[i].size != DAY_SIZE || !parse_day(texts[i].data, &out[i])) {
            return false;
        }
    }
    format->code = KIND_DAYS;
    format->suffix = "";
    format->suffix_size = 0;
    return true;
}

static bool find_fraction(const text_ref *texts, size_t count, size_t whole_size, size_t *digits, bool *omits)
{
    *digits = 0;
    *omits = false;
    for (size_t i = 0; i < count; i++) {
        size_t size = texts[i].size;
        if (size == whole_size) {
            *omits = true;
            continue;
        }
        if (size != whole_size + 4 && size != whole_size + 7) {
            return false;
        }
        size_t found = size - whole_size - 1;
        if (texts[i].data[SECOND_SIZE] != '.' || (*digits != 0 && found != *digits)) {
            return false;
        }
        *digits = found;
    }
    *omits = *omits && *digits != 0;
    return true;
}

bool dates_parse(const text_ref *texts, size_t count, int64_t *out, date_format *format)
{
    const char *first = texts[0].data;
    size_t first_size = texts[0].size;
    if (first_size < DAY_SIZE || first_size > DATE_TEXT_SIZE || !parse_day(first, out)) {
        return false;
    }
    if (first_size == DAY_SIZE) {
        return parse_days(texts, count, out, format);
    }
    char separator = first[10];
    if (first_size < SECOND_SIZE || (separator != 'T' && separator != ' ')) {
        return false;
    }
    size_t suffix_start = SECOND_SIZE;
    if (suffix_start < first_size && first[suffix_start] == '.') {
        suffix_start++;
        while (suffix_start < first_size && first[suffix_start] >= '0' && first[suffix_start] <= '9') {
            suffix_start++;
        }
    }
    const char *suffix = first + suffix_start;
    size_t suffix_size = first_size - suffix_start;
    size_t digits;
    bool omits;
    if (!suffix_is_valid(suffix, suffix_size) ||
        !find_fraction(texts, count, SECOND_SIZE + suffix_size, &digits, &omits)) {
        return false;
    }
    unsigned kind = KIND_SECONDS + (unsigned)(digits / 3);
    for (size_t i = 0; i < count; i++) {
        const char *text = texts[i].data;
        size_t size = texts[i].size;
        bool has_fraction = size != SECOND_SIZE + suffix_size;
        int64_t day;
        int64_t hour;
        int64_t minute;
        int64_t second;
        int64_t fraction = 0;
        if (!parse_day(text, &day) || text[10] != separator || !read_digits(text + 11, 2, &hour) || text[13] != ':' ||
            !read_digits(text + 14, 2, &minute) || text[16] != ':' || !read_digits(text + 17, 2, &second) ||
            hour > 23 || minute > 59 || second > 59 || memcmp(text + size - suffix_size, suffix, suffix_size) != 0) {
            return false;
        }
        if (has_fraction && (!read_digits(text + SECOND_SIZE + 1, digits, &fraction) || (omits && fraction == 0))) {
            return false;
        }
        out[i] = (86400 * day + 3600 * hour + 60 * minute + second) * UNITS_PER_SECOND[kind] + fraction;
    }
    format->code = kind | (separator == ' ' ? WITH_SPACE : 0u) | (omits ? OMITS_ZERO : 0u);
    format->suffix = suffix;
    format->suffix_size = suffix_size;
    return true;
}
