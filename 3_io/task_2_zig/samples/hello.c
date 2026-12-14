#include <stdio.h>
int counter = 42;
static int square(int x) { return x * x; }
int main(void) { printf("Hello, ELF! %d\n", square(counter)); return 0; }
