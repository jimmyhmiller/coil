/* Returning normally from choose(-7) or dropping its call to host_stop
   must both fail. The host observes the argument before terminating. */
#include <stdint.h>
#include <stdlib.h>

extern int64_t choose(int64_t);

_Noreturn void host_stop(int64_t n) {
    _Exit(n == -7 ? 77 : 76);
}

int main(void) {
    if (choose(41) != 42) return 1;
    choose(-7);
    return 2;
}
