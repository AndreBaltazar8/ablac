/* The C side the compile-time code calls: the library's checked export, which returns 1000 + the panic message's length when it caught one. */
#include <stdint.h>

int32_t border_element(int64_t index, int64_t *result, char *message, uint64_t capacity, uint64_t *length);

long long ct_border_element(long long index) {
    int64_t result = 0;
    char message[128];
    uint64_t length = 0;
    int32_t status = border_element(index, &result, message, sizeof message, &length);
    return status == 0 ? result : 1000 + (long long)length;
}
