// The two platform functions that the samples from the kv32 project use
#pragma once
void kv_putc(char c);
void __attribute__((noreturn)) kv_exit(int code);
