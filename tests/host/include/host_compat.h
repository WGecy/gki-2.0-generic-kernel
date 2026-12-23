#ifndef HOST_COMPAT_H
#define HOST_COMPAT_H
#include <stdbool.h>
#include <stddef.h>
#include <string.h>
/* Mirror <linux/types.h> fixed-width types without glibc/MinGW uint_fast32_t. */
typedef signed char int8_t;
typedef unsigned char uint8_t;
typedef short int16_t;
typedef unsigned short uint16_t;
typedef int int32_t;
typedef unsigned int uint32_t;
typedef __INT64_TYPE__ int64_t;
typedef __UINT64_TYPE__ uint64_t;
typedef __UINTPTR_TYPE__ uintptr_t;
#define likely(x) __builtin_expect(!!(x), 1)
#define unlikely(x) __builtin_expect(!!(x), 0)
#endif
