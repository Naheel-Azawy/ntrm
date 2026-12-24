/* unix sockets for ntrm: close-on-exec, and only for our own user */
#define _GNU_SOURCE
#include <sys/socket.h>
#include <sys/un.h>
#include <string.h>
#include <unistd.h>

static int addr_of(const char *path, struct sockaddr_un *a) {
	memset(a, 0, sizeof *a);
	a->sun_family = AF_UNIX;
	if (strlen(path) >= sizeof a->sun_path) return -1;
	strcpy(a->sun_path, path);
	return 0;
}

int nt_listen(const char *path) {
	struct sockaddr_un a;
	int fd;
	if (addr_of(path, &a) < 0) return -1;
	fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
	if (fd < 0) return -1;
	unlink(path);
	if (bind(fd, (struct sockaddr *)&a, sizeof a) < 0 || listen(fd, 32) < 0) { close(fd); return -1; }
	return fd;
}

int nt_connect(const char *path) {
	struct sockaddr_un a;
	int fd;
	if (addr_of(path, &a) < 0) return -1;
	fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd < 0) return -1;
	if (connect(fd, (struct sockaddr *)&a, sizeof a) < 0) { close(fd); return -1; }
	return fd;
}

int nt_accept(int s) {
	struct ucred c;
	socklen_t n = sizeof c;
	int fd = accept4(s, NULL, NULL, SOCK_CLOEXEC | SOCK_NONBLOCK);
	if (fd < 0) return -1;
	if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &c, &n) < 0 || c.uid != getuid()) { close(fd); return -1; }
	return fd;
}

#include <sys/prctl.h>
#include <signal.h>
void nt_die_with_parent(void) { prctl(PR_SET_PDEATHSIG, SIGHUP); }

static volatile sig_atomic_t nt_sig;
static void nt_note(int s) { nt_sig = s; }
void nt_on_signal(int s) {
	struct sigaction a;
	memset(&a, 0, sizeof a);
	a.sa_handler = nt_note;
	sigaction(s, &a, NULL);
}
int nt_got_signal(void) { return nt_sig; }
