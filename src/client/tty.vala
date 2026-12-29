// The terminal we are in: which tty, its size and cursor, and tmux.

namespace Tty {

	// the controlling terminal as /dev/pts/N, or null
	public string? controlling() {
		string stat;
		try {
			FileUtils.get_contents("/proc/self/stat", out stat);
		} catch (FileError e) {
			return null;
		}
		var p = stat.substring(stat.last_index_of_char(')') + 2).split(" ");
		if (p.length < 5) return null;
		int nr = int.parse(p[4]);
		int major = (nr >> 8) & 0xfff;
		int minor = (nr & 0xff) | ((nr >> 12) & 0xfff00);
		if (major < 136 || major > 143) return null;
		return "/dev/pts/%d".printf((major - 136) * 256 + minor);
	}

	// asks where the cursor is (1-based); false if nobody answers
	public bool cursor(int fd, out int row, out int col) {
		row = col = 1;
		// from the background, touching the terminal would stop us
		if (Posix.tcgetpgrp(fd) != Posix.getpgrp()) return false;
		Posix.termios old, raw;
		if (Posix.tcgetattr(fd, out old) != 0) return false;
		raw = old;
		raw.c_lflag &= ~(Posix.ICANON | Posix.ECHO);
		raw.c_cc[Posix.VMIN] = 0;
		raw.c_cc[Posix.VTIME] = 0;
		Posix.tcsetattr(fd, Posix.TCSANOW, raw);
		bool asked = Posix.write(fd, "\x1b[6n", 4) == 4;
		var got = new StringBuilder();
		bool ok = false;
		var fds = new Posix.pollfd[1];
		fds[0].fd = fd;
		fds[0].events = Posix.POLLIN;
		int64 end = get_monotonic_time() + 500000;
		while (asked && !ok && get_monotonic_time() < end) {
			if (Posix.poll(fds, 50) <= 0) continue;
			uint8 c = 0;
			if (Posix.read(fd, &c, 1) != 1) continue;
			got.append_c((char) c);
			if (c == 'R') {
				int at = got.str.last_index_of("\x1b[");
				if (at >= 0) {
					var p = got.str.substring(at + 2, got.len - at - 3).split(";");
					if (p.length == 2) {
						row = int.parse(p[0]);
						col = int.parse(p[1]);
						ok = true;
					}
				}
			}
		}
		Posix.tcsetattr(fd, Posix.TCSANOW, old);
		return ok;
	}
}

namespace Tmux {

	private string? run(string[] args) {
		string[] argv = { "tmux" };
		foreach (var a in args) argv += a;
		string output;
		int status;
		try {
			Process.spawn_sync(null, argv, null, SpawnFlags.SEARCH_PATH | SpawnFlags.STDERR_TO_DEV_NULL,
				null, out output, null, out status);
		} catch (SpawnError e) {
			return null;
		}
		// only the newline: empty first and last fields must survive
		return Process.if_exited(status) && Process.exit_status(status) == 0 ? output.chomp() : null;
	}

	public bool inside() {
		return (Environment.get_variable("TMUX") ?? "") != "";
	}

	private string pane() {
		return Environment.get_variable("TMUX_PANE") ?? "";
	}

	public class Info {
		public string client_tty = "";
		public string session = "";
		public string window = "";
		public int left = 0;
		public int top = 0;
		public int width = 80;
		public int height = 24;
		public bool visible = true;
		public int cols = 0;   // of the terminal around, once shown_on found it
		public int rows = 0;
	}

	public Info? query() {
		var out_line = run({ "display", "-p", "-t", pane(),
			"#{client_tty}\t#{session_id}\t#{window_id}\t#{pane_left}\t#{pane_top}\t#{pane_width}\t#{pane_height}\t" +
			"#{pane_in_mode}\t#{pane_active}\t#{window_zoomed_flag}\t#{window_active}\t#{status}\t#{status-position}" });
		if (out_line == null) return null;
		var p = out_line.split("\t");
		if (p.length != 13) return null;
		var i = new Info();
		i.client_tty = p[0];
		i.session = p[1];
		i.window = p[2];
		i.left = int.parse(p[3]);
		i.top = int.parse(p[4]);
		i.width = int.parse(p[5]);
		i.height = int.parse(p[6]);
		i.visible = p[7] != "1" && (p[9] != "1" || p[8] == "1");
		// pane rows are counted within the window: a status line above it
		// (one to five rows) moves every pane down
		if (p[12] == "top" && p[11] != "off") i.top += int.max(1, int.parse(p[11]));
		// a control client (ours, or another tool's) has no tty
		if (i.client_tty == "") i.client_tty = latest_client(i.session);
		return i;
	}

	private string latest_client(string session) {
		var list = run({ "list-clients", "-F", "#{client_activity}\t#{client_tty}\t#{session_id}" });
		string best = "";
		int64 when = -1;
		foreach (var line in (list ?? "").split("\n")) {
			var p = line.split("\t");
			if (p.length != 3 || p[1] == "" || p[2] != session) continue;
			int64 t = int64.parse(p[0]);
			if (t > when) {
				when = t;
				best = p[1];
			}
		}
		return best;
	}

	// is the pane on the screen of the client on `tty'
	public bool shown_on(string tty, Info i) {
		var clients = run({ "list-clients", "-F", "#{client_tty}\t#{window_id}\t#{client_width}\t#{client_height}" });
		if (clients == null) return false;
		foreach (var line in clients.split("\n")) {
			var p = line.split("\t");
			if (p.length != 4 || p[0] != tty) continue;
			i.cols = int.parse(p[2]);
			i.rows = int.parse(p[3]);
			return p[1] == i.window;
		}
		// list-clients has no window on old versions: the pane's own flags
		return false;
	}

	// null if requests can pass, else why not
	public string? unusable() {
		var v = run({ "-V" });
		if (v == null) return "cannot run tmux";
		var p = v.split(" ");
		if (p.length > 1) {
			var n = Lex.sub(p[1], "next-", "").split(".");
			int major = n.length > 0 ? int.parse(n[0]) : 0, minor = n.length > 1 ? int.parse(n[1]) : 0;
			if (major < 3 || (major == 3 && minor < 3)) return "tmux 3.3 or later is needed";
		}
		var a = run({ "show-options", "-Apv", "-t", pane(), "allow-passthrough" });
		if (a != "on" && a != "all") return "tmux needs `set -g allow-passthrough on'";
		return null;
	}

	// the APC, wrapped for passthrough
	public string wrap(string seq) {
		return "\x1bPtmux;" + Lex.sub(seq, "\x1b", "\x1b\x1b") + "\x1b\\";
	}
}
