#ifndef HOST_LINUX_OVERFLOW_H
#define HOST_LINUX_OVERFLOW_H
#define check_add_overflow(a, b, res) __builtin_add_overflow((a), (b), (res))
#endif
