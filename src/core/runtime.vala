// Where terminals are found: one directory per terminal surface holding its
// socket and key, and a registry from tty to that directory.
//   $XDG_RUNTIME_DIR/ntrm/PID-N/{sock,key}
//   $XDG_RUNTIME_DIR/ntrm/tty/pts-M -> ../PID-N

namespace Runtime {

	// The `ntrm` to run from a program that asks for "this one". The graphical
	// host is installed apart from it (PREFIX/lib/ntrm/ntrm-ui, the client in
	// PREFIX/bin) and lies beside it in a build tree
	public string client_path(string? self = null) {
		string exe = self ?? "";
		if (self == null) {
			try {
				exe = FileUtils.read_link("/proc/self/exe");
			} catch (FileError e) {}
		}
		// (deleted): installed anew while this one runs
		if (exe.has_suffix(" (deleted)")) exe = exe.substring(0, exe.length - 10);
		if (exe != "" && !exe.has_suffix("-ui")) return exe;
		if (exe != "") {
			string beside = exe.substring(0, exe.length - 3);
			if (FileUtils.test(beside, FileTest.IS_REGULAR) &&
				FileUtils.test(beside, FileTest.IS_EXECUTABLE)) return beside;
			string installed = Path.get_dirname(Path.get_dirname(Path.get_dirname(exe))) + "/bin/ntrm";
			if (FileUtils.test(installed, FileTest.IS_EXECUTABLE)) return installed;
		}
		return Environment.find_program_in_path("ntrm") ?? "ntrm";
	}

	// a private directory owned by us, or null
	private bool private_dir(string path) {
		Posix.mkdir(path, 0700);
		Posix.Stat st;
		if (Posix.lstat(path, out st) != 0) return false;
		if (!Posix.S_ISDIR(st.st_mode) || st.st_uid != Posix.getuid()) return false;
		if ((st.st_mode & 0077) != 0) Posix.chmod(path, 0700);
		return true;
	}

	public string? root() {
		string? x = Environment.get_variable("XDG_RUNTIME_DIR");
		string r = x != null && x != "" ? x + "/ntrm" : "/tmp/ntrm-%u".printf((uint) Posix.getuid());
		if (!private_dir(r) || !private_dir(r + "/tty")) return null;
		return r;
	}

	private string tty_name(string tty) {
		return Lex.sub(Lex.sub(tty, "/dev/", ""), "/", "-");
	}

	public string new_key() {
		uint8 raw[16];
		int fd = Posix.open("/dev/urandom", Posix.O_RDONLY);
		if (fd < 0 || Posix.read(fd, raw, 16) != 16) GLib.error("no random source");
		Posix.close(fd);
		var b = new StringBuilder();
		foreach (var c in raw) b.append_printf("%02x", c);
		return b.str;
	}

	// creates the directory and key file of one terminal
	public string? create(int seq, string tty, string key) {
		var r = root();
		if (r == null) return null;
		var dir = "%s/%d-%d".printf(r, (int) Posix.getpid(), seq);
		if (!private_dir(dir)) return null;
		int fd = Posix.open(dir + "/key", Posix.O_WRONLY | Posix.O_CREAT | Posix.O_TRUNC, 0600);
		if (fd < 0) return null;
		bool written = Posix.write(fd, key, key.length) == key.length;
		written = Posix.close(fd) == 0 && written;
		var link = r + "/tty/" + tty_name(tty);
		FileUtils.unlink(link);
		if (!written || FileUtils.symlink(dir, link) != 0) {
			// half made: leave nothing that could be found or read
			FileUtils.unlink(dir + "/key");
			DirUtils.remove(dir);
			return null;
		}
		return dir;
	}

	public void remove(string dir, string tty) {
		var r = root();
		if (r == null) return;
		var link = r + "/tty/" + tty_name(tty);
		try {
			if (FileUtils.read_link(link) == dir) FileUtils.unlink(link);
		} catch (FileError e) {}
		FileUtils.unlink(dir + "/sock");
		FileUtils.unlink(dir + "/key");
		DirUtils.remove(dir);
	}

	// the directory and key of the terminal on `tty', if it is one of ours
	public bool lookup(string tty, out string dir, out string key) {
		dir = "";
		key = "";
		var r = root();
		if (r == null) return false;
		try {
			dir = FileUtils.read_link(r + "/tty/" + tty_name(tty));
			FileUtils.get_contents(dir + "/key", out key);
		} catch (FileError e) {
			return false;
		}
		int pid = int.parse(Path.get_basename(dir).split("-")[0]);
		return pid > 0 && Posix.kill((Posix.pid_t) pid, 0) == 0;
	}

	// the directories of the terminals of one process, the window's own first
	public string[] of_process(int pid) {
		string[] found = {};
		var r = root();
		if (r == null) return found;
		try {
			var d = Dir.open(r);
			unowned string? n;
			while ((n = d.read_name()) != null)
				if (n.has_prefix("%d-".printf(pid))) found += r + "/" + n;
		} catch (FileError e) {}
		var sorted = new GenericArray<string>();
		foreach (var s in found) sorted.add(s);
		sorted.sort((a, b) => int.parse(a.substring(a.last_index_of_char('-') + 1)) -
			int.parse(b.substring(b.last_index_of_char('-') + 1)));
		return sorted.steal();
	}
}
