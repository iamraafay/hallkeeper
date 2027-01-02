// Watches without any special permission: every few milliseconds it looks for new simctl, xcodebuild and xcrun processes of this
// user and writes down the command text, folder, parents and whether Claude Code's marker is in the environment.
// track SECONDS EVERY_MS
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <unistd.h>
static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec + t.tv_usec / 1e6; }
static const char *base(const char *p) { const char *n = strrchr(p, '/'); return n ? n + 1 : p; }
static char buffer[1 << 20];
int main(int c, char **v) {
  double end = now() + atof(v[1]); int every = atoi(v[2]); long rounds = 0;
  static pid_t all[20000]; static struct { pid_t pid; double began; char name[16]; } seen[8192]; int s = 0;
  setvbuf(stdout, 0, _IOLBF, 0);
  while (now() < end) {
    int n = proc_listpids(PROC_UID_ONLY, getuid(), all, sizeof all) / sizeof(pid_t); rounds++;
    for (int i = 0; i < n; i++) {
      struct proc_bsdinfo b; if (proc_pidinfo(all[i], PROC_PIDTBSDINFO, 0, &b, sizeof b) <= 0) continue;
      double began = b.pbi_start_tvsec + b.pbi_start_tvusec / 1e6; if (now() - began > 3) continue;
      char path[PROC_PIDPATHINFO_MAXSIZE] = ""; proc_pidpath(all[i], path, sizeof path); const char *name = base(path);
      if (strcmp(name, "simctl") && strcmp(name, "xcodebuild") && strcmp(name, "xcrun")) continue;
      int known = 0; for (int k = s - 1; k >= 0 && k > s - 400; k--) if (seen[k].pid == all[i] && seen[k].began == began && !strcmp(seen[k].name, name)) { known = 1; break; }
      if (known || s >= 8192) continue;
      int mib[] = {CTL_KERN, KERN_PROCARGS2, all[i]}; size_t size = sizeof buffer; char text[2048] = ""; int marker = 0;
      if (sysctl(mib, 3, buffer, &size, 0, 0) == 0 && size > 4) {
        int count; memcpy(&count, buffer, 4); char *p = buffer + 4, *stop = buffer + size;
        while (p < stop && *p) p++; while (p < stop && !*p) p++;
        for (int k = 0; p < stop; k++) { if (k < count) { strlcat(text, k ? " " : "", sizeof text); strlcat(text, p, sizeof text); } else if (!strncmp(p, "CLAUDECODE=", 11)) marker = 1; p += strlen(p) + 1; }
      }
      if (!*text) continue; // Gone or not ready yet: it is tried again in the next round.
      seen[s].pid = all[i]; seen[s].began = began; strlcpy(seen[s++].name, name, 16);
      struct proc_vnodepathinfo f; const char *folder = proc_pidinfo(all[i], PROC_PIDVNODEPATHINFO, 0, &f, sizeof f) > 0 ? f.pvi_cdir.vip_path : "?";
      char parents[1024] = ""; pid_t up = b.pbi_ppid;
      for (int k = 0; k < 20 && up > 1; k++) { struct proc_bsdinfo q; char pp[PROC_PIDPATHINFO_MAXSIZE] = ""; if (proc_pidinfo(up, PROC_PIDTBSDINFO, 0, &q, sizeof q) <= 0) break; proc_pidpath(up, pp, sizeof pp); strlcat(parents, ">", sizeof parents); strlcat(parents, base(pp), sizeof parents); up = q.pbi_ppid; }
      printf("%s|%.0fms|%s|folder=%s|marker=%d|from=%s\n", name, (now() - began) * 1000, text, folder, marker, parents);
    }
    usleep(every * 1000);
  }
  struct rusage r; getrusage(RUSAGE_SELF, &r);
  printf("END rounds=%ld cpu=%.1f%% of one core\n", rounds, 100 * (r.ru_utime.tv_sec + r.ru_stime.tv_sec + (r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6) / atof(v[1]));
}
