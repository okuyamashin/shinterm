#include "cpty.h"
#include <util.h>
#include <unistd.h>
#include <stdlib.h>
#include <signal.h>
#include <sys/ioctl.h>

int cpty_spawn(const char *shell, const char *argv0, unsigned short rows, unsigned short cols, pid_t *out_pid) {
    struct winsize ws = {0};
    ws.ws_row = rows;
    ws.ws_col = cols;
    int master = -1;
    pid_t pid = forkpty(&master, NULL, NULL, &ws);
    if (pid < 0) return -1;
    if (pid == 0) {
        // ---- 子プロセス ----
        signal(SIGPIPE, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        setenv("TERM", "xterm-256color", 1);
        setenv("COLORTERM", "truecolor", 1);
        setenv("TERM_PROGRAM", "ShinTerm", 1);
        unsetenv("TERM_PROGRAM_VERSION");
        if (!getenv("LANG")) setenv("LANG", "ja_JP.UTF-8", 1);
        const char *home = getenv("HOME");
        if (home) chdir(home);
        execl(shell, argv0, (char *)NULL);
        _exit(127);
    }
    *out_pid = pid;
    return master;
}

int cpty_resize(int fd, unsigned short rows, unsigned short cols) {
    struct winsize ws = {0};
    ws.ws_row = rows;
    ws.ws_col = cols;
    return ioctl(fd, TIOCSWINSZ, &ws);
}
