// A watchdog without any permission from Apple: looks at this user's processes every few milliseconds.
// watch MODE SECONDS EVERY_MS HOLD_S    MODE: see | hold (pause, then let go on) | stop
#include <libproc.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/time.h>
#include <unistd.h>
static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec + t.tv_usec / 1e6; }
int main(int c, char **v) {
  const char *mode = v[1]; double end = now() + atof(v[2]); int every = atoi(v[3]); double hold = atof(v[4]);
  static pid_t old[20000], all[20000]; int olds = 0, rounds = 0, first = 1;
  struct { pid_t pid; double at; } held[64]; int helds = 0;
  setvbuf(stdout, 0, _IONBF, 0);
  while (now() < end) {
    int n = proc_listpids(PROC_UID_ONLY, getuid(), all, sizeof all) / sizeof(pid_t); rounds++;
    for (int i = 0; i < n; i++) {
      // A shell becomes the tool without getting a new number, so names are looked at each time for young ones.
      struct proc_bsdinfo b; if (proc_pidinfo(all[i], PROC_PIDTBSDINFO, 0, &b, sizeof b) <= 0) continue;
      double began = b.pbi_start_tvsec + b.pbi_start_tvusec / 1e6; if (now() - began > 5) continue;
      int known = 0; for (int k = 0; k < olds; k++) if (old[k] == all[i]) { known = 1; break; }
      if (known) continue;
      char path[PROC_PIDPATHINFO_MAXSIZE] = ""; proc_pidpath(all[i], path, sizeof path);
      char *name = strrchr(path, '/'); name = name ? name + 1 : path;
      if (strcmp(name, "simctl") && strcmp(name, "xcodebuild")) continue;
      if (olds < 20000) old[olds++] = all[i];
      if (first) continue;
      if (!strcmp(mode, "hold")) { kill(all[i], SIGSTOP); if (helds < 64) { held[helds].pid = all[i]; held[helds++].at = now(); } }
      if (!strcmp(mode, "stop")) kill(all[i], SIGTERM);
      printf("%s %s %d, %.0f ms after it began\n", mode, name, all[i], (now() - began) * 1000);
    }
    first = 0;
    for (int k = 0; k < helds; k++) if (held[k].pid && now() - held[k].at > hold) { kill(held[k].pid, SIGCONT); printf("let go %d\n", held[k].pid); held[k].pid = 0; }
    usleep(every * 1000);
  }
  struct rusage r; getrusage(RUSAGE_SELF, &r);
  double cpu = r.ru_utime.tv_sec + r.ru_stime.tv_sec + (r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6;
  printf("seen %d, rounds %d, %.1f%% of one core\n", olds, rounds, 100 * cpu / atof(v[2]));
}
