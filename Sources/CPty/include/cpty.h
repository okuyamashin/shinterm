#ifndef CPTY_H
#define CPTY_H
#include <sys/types.h>

/// 疑似端末(PTY)を作り、子プロセスでシェルを起動する。マスター側の fd を返す（失敗時 -1）。
int cpty_spawn(const char *shell, const char *argv0, unsigned short rows, unsigned short cols, pid_t *out_pid);

/// 端末サイズの変更をカーネル（→ 子プロセスへ SIGWINCH）に通知する。
int cpty_resize(int fd, unsigned short rows, unsigned short cols);

#endif
