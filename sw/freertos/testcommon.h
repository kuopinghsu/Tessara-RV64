#pragma once
#include <stdint.h>
#include "kv_platform.h"
static inline void console_putc(char c) { kv_putc(c); }
static inline void console_puts(const char *s) { while (*s) kv_putc(*s++); }
static inline void exit_sim(int code) { kv_exit(code); }
