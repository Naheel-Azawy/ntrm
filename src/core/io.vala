// Non-blocking line input and queued output on the GLib main loop, and the
// few unix socket calls needed.

namespace Sys {
	[CCode (cname = "nt_listen")]
	public extern int listen(string path);
	[CCode (cname = "nt_connect")]
	public extern int connect(string path);
	[CCode (cname = "nt_accept")]
	public extern int accept(int fd);   // -1 unless the peer is our own user

	[CCode (cname = "nt_on_signal")]
	public extern void on_signal(int signum);
	[CCode (cname = "nt_got_signal")]
	public extern int got_signal();

	public void nonblock(int fd) {
		Posix.fcntl(fd, Posix.F_SETFL, Posix.fcntl(fd, Posix.F_GETFL) | Posix.O_NONBLOCK);
	}
	public void cloexec(int fd) {
		Posix.fcntl(fd, Posix.F_SETFD, Posix.FD_CLOEXEC);
	}
}

public delegate bool FdFunc(int fd, IOCondition cond);

// (IOChannel.add_watch does not keep a closure alive; this does)
[CCode (cname = "g_unix_fd_add_full", cheader_filename = "glib-unix.h")]
private extern uint unix_fd_add_full(int priority, int fd, IOCondition cond, owned FdFunc f);

// calls `f' while the descriptor is ready, until it returns false
public uint fd_watch(int fd, IOCondition cond, owned FdFunc f) {
	return unix_fd_add_full(Priority.DEFAULT, fd, cond, (owned) f);
}

public delegate void LineFunc(string line);
public delegate void DoneFunc();

public class LineReader {
	private int fd;
	private uint src = 0;
	private StringBuilder buf = new StringBuilder();
	private bool skipping = false;   // inside an over-long line
	private LineFunc on_line;
	private DoneFunc on_eof;
	public bool eof = false;

	public LineReader(int fd, owned LineFunc on_line, owned DoneFunc on_eof) {
		this.fd      = fd;
		this.on_line = (owned) on_line;
		this.on_eof  = (owned) on_eof;
		this.src = fd_watch(fd, IOCondition.IN | IOCondition.HUP | IOCondition.ERR, (f, c) => this.read_some());
	}

	public void stop() {
		if (this.src != 0) Source.remove(this.src);
		this.src = 0;
	}

	private bool read_some() {
		uint8 chunk[16384];
		var n = Posix.read(this.fd, chunk, chunk.length);
		if (n < 0 && (Posix.errno == Posix.EAGAIN || Posix.errno == Posix.EINTR)) return true;
		if (n <= 0) {
			this.eof = true;
			this.src = 0;
			if (this.buf.len > 0 && !this.skipping) this.on_line(this.buf.str);
			this.buf.truncate(0);
			this.on_eof();
			return false;
		}
		int start = 0;
		for (int i = 0; i < n; i++) {
			if (chunk[i] != '\n') continue;
			this.append(&chunk[start], i - start);
			if (!this.skipping) {
				this.on_line(this.buf.str);
				if (this.src == 0) return false; // stopped by the callback
			}
			this.skipping = false;
			this.buf.truncate(0);
			start = i + 1;
		}
		this.append(&chunk[start], (int) n - start);
		return true;
	}

	private void append(uint8* p, int len) {
		if (len <= 0 || this.skipping) return;
		if (this.buf.len + len > Limit.LINE + 1) {
			this.skipping = true;
			this.on_line(string.nfill(Limit.LINE + 1, 'x')); // reported as too long
			return;
		}
		this.buf.append_len((string) p, len);
	}
}

// Output that never blocks the loop
public class Writer {
	private int fd;
	private uint src = 0;
	private ByteArray buf = new ByteArray();
	public bool broken = false;
	public bool close_when_done = false;
	private const uint MAX = 32 * 1024 * 1024;

	public Writer(int fd) {
		this.fd = fd;
		Sys.nonblock(fd);
	}

	public void write(string s) {
		if (this.broken || this.buf.len + s.length > MAX) return;
		this.buf.append(s.data);
		if (this.src == 0) this.drain();
	}

	private bool drain() {
		while (this.buf.len > 0) {
			var n = Posix.write(this.fd, this.buf.data, this.buf.len);
			if (n > 0) {
				this.buf.remove_range(0, (uint) n);
				continue;
			}
			if (n < 0 && Posix.errno == Posix.EINTR) continue;
			if (n < 0 && Posix.errno == Posix.EAGAIN) {
				if (this.src == 0) this.src = fd_watch(this.fd, IOCondition.OUT, (f, c) => {
					if (this.drain()) return true;
					this.src = 0;
					return false;
				});
				return true;
			}
			this.broken = true;
			this.buf.set_size(0);
		}
		if (this.close_when_done) this.close();
		return false;
	}

	// write out what is left, waiting at most about a second
	public void flush() {
		for (int i = 0; i < 100 && this.buf.len > 0 && !this.broken; i++) {
			var n = Posix.write(this.fd, this.buf.data, this.buf.len);
			if (n > 0) this.buf.remove_range(0, (uint) n);
			else if (Posix.errno == Posix.EAGAIN) Thread.usleep(10000);
			else break;
		}
	}

	public void close() {
		if (this.src != 0) Source.remove(this.src);
		this.src = 0;
		if (this.fd >= 0) Posix.close(this.fd);
		this.fd = -1;
		this.broken = true;
	}
}
