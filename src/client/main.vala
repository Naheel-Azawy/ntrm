// `ntrm': decides where the interface goes. In an ntrm terminal it relays to
// it; otherwise it starts `ntrm-ui'.

int to_window(string[] args) {
	string exe = "";
	try {
		exe = Path.get_dirname(FileUtils.read_link("/proc/self/exe"));
	} catch (FileError e) {}
	string[] argv = { "ntrm" };
	foreach (var a in args[1:args.length]) argv += a;
	argv += null;
	foreach (var path in new string[] { exe + "/ntrm-ui", exe + "/../lib/ntrm/ntrm-ui" }) {
		if (FileUtils.test(path, FileTest.IS_EXECUTABLE)) Posix.execv(path, argv);
	}
	stderr.printf("ntrm: ntrm-ui is not installed\n");
	return 2;
}

// the terminal this program talks to: ours, or the tmux client's
bool find_host(out string dir, out string key, out string? tty, out bool tmux, out Tmux.Info? pane, string given = "") {
	dir = "";
	key = "";
	pane = null;
	tty = given != "" ? given : Tty.controlling();
	tmux = Tmux.inside();
	// a tmux pane is never registered: a registered tty means $TMUX is stale
	string d0, k0;
	if (tmux && tty != null && Runtime.lookup(tty, out d0, out k0)) tmux = false;
	if (tmux) {
		pane = Tmux.query();
		tty = pane == null ? null : pane.client_tty;
	}
	return tty != null && tty != "" && Runtime.lookup(tty, out dir, out key) &&
		FileUtils.test(dir + "/sock", FileTest.EXISTS);
}

// `ntrm key [--pid=PID|--tty=PATH] KEY...': status 0 if one was taken
int send_key(string[] args) {
	int pid = 0;
	string tty = "", keys = "";
	foreach (var a in args) {
		if (a.has_prefix("--pid=")) pid = int.parse(a.substring(6));
		else if (a.has_prefix("--tty=")) tty = a.substring(6);
		else if (a == "" || a.has_prefix("--") || a.index_of_char(' ') >= 0 || a.index_of_char('\n') >= 0) keys = "\n";
		else if (keys != "\n") keys += " " + a;
		if (a.has_prefix("--pid=") && pid <= 0) keys = "\n";
	}
	if (keys == "" || keys.has_prefix("\n")) {
		stderr.printf("usage: ntrm key [--pid=PID|--tty=PATH] KEY...\n");
		return 2;
	}
	string[] dirs = {};
	if (pid > 0) {
		dirs = Runtime.of_process(pid);
	} else {
		string d, k;
		string? t;
		bool m;
		Tmux.Info? p;
		if (find_host(out d, out k, out t, out m, out p, tty)) dirs += d;
	}
	Posix.signal(Posix.Signal.PIPE, Posix.SIG_IGN);
	foreach (var d in dirs) {
		string key;
		try {
			FileUtils.get_contents(d + "/key", out key);
		} catch (FileError e) {
			continue;
		}
		int fd = Sys.connect(d + "/sock");
		if (fd < 0) continue;
		string line = "key " + key + keys + "\n";
		var fds = new Posix.pollfd[1];
		fds[0].fd = fd;
		fds[0].events = Posix.POLLIN;
		uint8 c = 0;
		bool ok = Posix.write(fd, line, line.length) == line.length &&
			Posix.poll(fds, 1000) > 0 && Posix.read(fd, &c, 1) == 1 && c == 'o';
		Posix.close(fd);
		if (ok) return 0;
	}
	return 1;
}

int main(string[] args) {
	Intl.setlocale(LocaleCategory.ALL, "");
	if ((args.length == 2 || args.length == 3 && args[2].has_prefix("--tty=")) && args[1] == "--inside") {
		string d, k;
		string? t;
		bool m;
		Tmux.Info? p;
		string on = args.length == 3 ? args[2].substring(6) : "";
		return find_host(out d, out k, out t, out m, out p, on) && (!m || Tmux.unusable() == null) ? 0 : 1;
	}
	if (args.length > 1 && args[1] == "key") return send_key(args[2:args.length]);
	var inv = Invocation.parse(args);
	foreach (var a in args[1:args.length]) {
		if (a == "-e" || a == "--") break;
		if (a == "--help") { print("%s", Invocation.HELP); return 0; }
		if (a == "--version") { print("ntrm %s\n", VERSION); return 0; }
	}
	if (args.length > 1 && args[1] == "shell-lib") {
		print("%s", SHELL_LIB);
		return 0;
	}
	if (inv.error != null) {
		stderr.printf("ntrm: %s\n", inv.error);
		return 2;
	}
	// a named terminal means an element there, never a window
	if (inv.tty != "") {
		Posix.Stat st = {};
		if (inv.window || inv.kind == Kind.TERM || !inv.tty.has_prefix("/dev/") ||
		    Posix.stat(inv.tty, out st) != 0 || !Posix.S_ISCHR(st.st_mode) || st.st_uid != Posix.getuid()) {
			stderr.printf("ntrm: --tty needs a terminal of yours, and no window\n");
			return 2;
		}
	}
	if (inv.kind == Kind.TERM || inv.window) return to_window(args);
	// colors and CSS belong to a window: an element of a terminal has none
	bool styled = false;
	foreach (var k in new string[] { "css", "nb", "nf", "sb", "sf" })
		if (inv.setting(k) != "") styled = true;
	if (styled && !inv.in_line) return to_window(args);
	if (styled) stderr.printf("ntrm: colors and CSS are ignored inline\n");

	string dir, key;
	string? tty;
	bool tmux;
	Tmux.Info? pane;
	if (!find_host(out dir, out key, out tty, out tmux, out pane, inv.tty)) {
		if (inv.in_line) {
			stderr.printf("ntrm: --inline needs an ntrm terminal\n");
			return 2;
		}
		return to_window(args);
	}
	if (tmux) {
		var why = Tmux.unusable();
		if (why != null) {
			stderr.printf("ntrm: %s\n", why);
			return 2;
		}
	}
	Posix.signal(Posix.Signal.PIPE, Posix.SIG_IGN);
	var relay = new Relay(inv, dir, key, tty, tmux);
	relay.set_pane(pane);
	return relay.run();
}
