// Stands in for an agent: a program called "claude" that runs a command in a shell.
#include <stdlib.h>
#include <sys/wait.h>
int main(int c, char **v) { int s = system(v[1]); return WIFEXITED(s) ? WEXITSTATUS(s) : 1; }
