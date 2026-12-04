/**
 * @file launcher.c
 * @brief Executable of Homebridge.app: runs the command given in its arguments as a child
 *        and stays alive as its parent until it exits.
 *
 * macOS privacy controls (camera, microphone) attribute a child's access to its responsible
 * process, which is this launcher, so the grant belongs to the app's stable signature. If the
 * app instead exec'd node, the grant would belong to node, whose Homebrew ad-hoc signature
 * changes on every upgrade and brings the permission prompts back.
 */

#include <errno.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

/** PID of the spawned command; 0 until it has started. */
static volatile sig_atomic_t child_pid = 0;

/** Signals launchd or a user may send to stop or reload the service, passed on to the child. */
static const int forwarded_signals[] = {SIGTERM, SIGINT, SIGHUP, SIGQUIT};

/**
 * @brief Passes a received signal on to the child process.
 * @param sig The signal number received.
 */
static void forward_signal(int sig) {
  if (child_pid > 0) kill(child_pid, sig);
}

/**
 * @brief Spawns argv[1..] (searched on PATH) and waits for it.
 * @param argc Argument count.
 * @param argv The command to run and its arguments, starting at argv[1].
 * @return The child's exit status, 128 + signal if it was killed, or 127 if it could not start.
 */
int main(int argc, char *argv[]) {
  if (argc < 2) {
    fprintf(stderr, "usage: %s command [args...]\n", argv[0]);
    return 64;
  }

  struct sigaction sa = {.sa_handler = forward_signal};
  sigemptyset(&sa.sa_mask);
  for (size_t i = 0; i < sizeof forwarded_signals / sizeof *forwarded_signals; i++)
    sigaction(forwarded_signals[i], &sa, NULL);

  pid_t pid;
  int err = posix_spawnp(&pid, argv[1], NULL, NULL, &argv[1], environ);
  if (err != 0) {
    fprintf(stderr, "homebridge launcher: cannot run %s: %s\n", argv[1], strerror(err));
    return 127;
  }
  child_pid = pid;

  int status;
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR) return 1;
  }
  return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
