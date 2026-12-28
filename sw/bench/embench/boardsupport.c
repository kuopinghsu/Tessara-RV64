// Embench-IoT on the bare core: the suite's main.c calls these around the timed part.  rt.c counts cycles and instructions there and
// prints them; the program's own check of its results becomes the exit code.
void setStats(int on);
void initialise_board(void) {}
void __attribute__((noinline)) start_trigger(void) { setStats(1); }
void __attribute__((noinline)) stop_trigger(void) { setStats(0); }
