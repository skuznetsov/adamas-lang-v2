#define _DARWIN_C_SOURCE
#include "scalar_export.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

static int32_t part_score(const uint8_t *bytes, size_t start, size_t end, int32_t index)
{
    int32_t sum = 0;
    for (size_t i = start; i < end; ++i) sum += bytes[i];
    return index * (100000 + (int32_t)(end - start) * 257 + sum);
}

static int32_t reference_split(const uint8_t *bytes, size_t start, size_t end,
                               int32_t line_index)
{
    int32_t total = 0, field = 0;
    for (size_t i = start; i <= end; ++i) {
        if (i != end && bytes[i] != ',') continue;
        total += line_index * 1000000 + part_score(bytes, start, i, ++field);
        start = i + 1;
    }
    return total;
}

static int32_t reference_value(const uint8_t *bytes, size_t start, size_t count, int32_t mode)
{
    size_t end = start + count;
    if (mode == 0) return reference_split(bytes, start, end, 0);
    int32_t total = 0, line = 0;
    while (start < end) {
        const uint8_t *lf = memchr(bytes + start, '\n', end - start);
        size_t stop = lf ? (size_t)(lf - bytes) : end;
        if (lf && stop > start && bytes[stop - 1] == '\r') --stop;
        ++line;
        total += mode == 1 ? part_score(bytes, start, stop, line)
                           : reference_split(bytes, start, stop, line);
        start = lf ? (size_t)(lf - bytes) + 1 : end;
    }
    return total;
}

static int check_value(const uint8_t *bytes, size_t extent, int32_t start, int32_t count,
                       int32_t mode, int32_t expected)
{
    struct fields_result result = {0};
    int status = fields(bytes, (uint64_t)extent, start, count, mode, &result);
    if (status != FIELDS_OK || result.value != expected || result.detail || result.cleanup) {
        fprintf(stderr, "fields(start=%d,count=%d,mode=%d): status=%d value=%d expected=%d detail=%d cleanup=%d\n",
                start, count, mode, status, result.value, expected, result.detail, result.cleanup);
        return __LINE__;
    }
    return 0;
}

static int check_reference(const uint8_t *bytes, size_t extent, int32_t start, int32_t count,
                           int32_t mode)
{
    return check_value(bytes, extent, start, count, mode,
                       reference_value(bytes, (size_t)start, (size_t)count, mode));
}

static int check_guarded(uint8_t *end, size_t start, const uint8_t *text, size_t count, int32_t mode)
{
    uint8_t *input = end - start - count;
    for (size_t i = 0; i < start; ++i) input[i] = 0xee;
    memcpy(input + start, text, count);
    return check_reference(input, start + count, (int32_t)start, (int32_t)count, mode);
}

int main(void)
{
    static const uint8_t comma[] = {44};
    static const uint8_t terminal_field[] = {'x', 44};
    static const uint8_t crlf[] = {'x', 13, 10};
    static const uint8_t bare_cr[] = {'x', 13};
    static const uint8_t nested[] = {'a', 44, 'b', 10, 'c', 44};

    if (check_value(NULL, 0, 0, 0, 0, 100000)) return 1;
    if (check_value(NULL, 0, 0, 0, 1, 0)) return 2;
    if (check_value(comma, sizeof(comma), 0, 1, 0, 300000)) return 3;
    if (check_value(terminal_field, sizeof(terminal_field), 0, 2, 0, 300377)) return 4;
    if (check_value(crlf, sizeof(crlf), 0, 3, 1, 100377)) return 5;
    if (check_value(bare_cr, sizeof(bare_cr), 0, 2, 1, 100647)) return 6;
    if (check_reference(nested, sizeof(nested), 0, (int32_t)sizeof(nested), 2)) return 7;

    struct fields_result result = {0};
    if (fields(comma, sizeof(comma), 1, 1, 0, &result) != FIELDS_INVALID || result.detail != 1) return 15;
    if (fields(comma, sizeof(comma), -1, 1, 1, &result) != FIELDS_INVALID || result.detail != -1) return 16;

    static const uint8_t alphabet[] = {0, 44, 10, 13, 'x'};
    uint8_t framed[8];
    for (size_t length = 0; length <= 4; ++length) {
        unsigned cases = 1;
        for (size_t i = 0; i < length; ++i) cases *= sizeof(alphabet);
        for (unsigned code = 0; code < cases; ++code) {
            memset(framed, 0xee, sizeof(framed));
            unsigned digits = code;
            for (size_t i = 0; i < length; ++i) {
                framed[2 + i] = alphabet[digits % sizeof(alphabet)];
                digits /= sizeof(alphabet);
            }
            for (int32_t mode = 0; mode < 3; ++mode) {
                if (check_reference(framed, length + 4, 2, (int32_t)length, mode)) return 8;
            }
        }
    }

    size_t page = (size_t)sysconf(_SC_PAGESIZE);
    uint8_t *mapping = mmap(NULL, 2 * page, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (mapping == MAP_FAILED) return 9;
    if (mprotect(mapping, page, PROT_READ | PROT_WRITE)) return 10;
    uint8_t *end = mapping + page;
    if (check_guarded(end, 3, terminal_field, sizeof(terminal_field), 0)) return 11;
    if (check_guarded(end, 2, crlf, sizeof(crlf), 1)) return 12;
    if (check_guarded(end, 2, bare_cr, sizeof(bare_cr), 1)) return 13;
    memcpy(end - sizeof(nested), nested, sizeof(nested));
    if (mprotect(mapping, page, PROT_READ)) return 17;
    if (check_reference(end - sizeof(nested), sizeof(nested), 0, (int32_t)sizeof(nested), 2)) return 18;
    if (munmap(mapping, 2 * page)) return 14;
    return 0;
}
