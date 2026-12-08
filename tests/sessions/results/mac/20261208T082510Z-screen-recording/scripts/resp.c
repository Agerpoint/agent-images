#include <stdio.h>
#include <stdlib.h>
#include <dlfcn.h>
#include <sys/types.h>
int main(int argc, char **argv) {
  typedef pid_t (*fn)(pid_t);
  fn f = (fn)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
  if (!f) { puts("symbol not found"); return 1; }
  for (int i = 1; i < argc; i++) { pid_t p = atoi(argv[i]); printf("pid %d responsible_pid %d\n", p, f(p)); }
  return 0;
}
