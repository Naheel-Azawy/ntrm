// One menu/script/exec/show/ask run: where its protocol lines come from and
// what to do with the events. The same for a window and for an inline element.

public class Session {
	private Invocation inv;
	private LineReader? reader = null;
	private Writer? to_child = null;
	private LineReader? aux = null;
	private string block_end = "";   // the main input is inside a data block
	private GenericArray<string> held = new GenericArray<string>();
	private Writer stdout_w;
	private Pid child = 0;
	private bool child_done = false;
	private bool finished = false;
	public int status = 0;

	public signal void line(string l);       // to the screen
	public signal void done(int status);     // the run is over
	public signal void child_gone();         // exec: the program ended
	public signal void input_end();          // stdin is read

	public Session(Invocation inv) {
		this.inv = inv;
		this.stdout_w = new Writer(1);
	}

	public bool start() {
		foreach (unowned string l in this.inv.preamble.data) this.send_line(l);
		switch (this.inv.kind) {
		case Kind.MENU:
			if (this.inv.builtin != "") this.input_end();   // nothing to read
			else this.read_fd(0, true);
			break;
		case Kind.SCRIPT:
			if (this.inv.aux != "" && !this.open_aux()) return false;
			this.read_fd(0, false);
			break;
		case Kind.SHOW:
			if (this.inv.files.length == 0) {
				if (this.inv.setting("layout") == "") this.line(":: set layout=text ansi=on");
				this.read_fd(0, true);
			} else {
				this.show_files();
				// held: its program may move it with `:: window' lines
				if (this.inv.hold) this.read_fd(0, false);
				else this.input_end();
			}
			break;
		case Kind.EXEC:
			return this.spawn();
		default:
			break;
		}
		return true;
	}

	private void show_files() {
		bool images = true;
		string[] paths = {};
		foreach (var f in this.inv.files) {
			var p = Path.is_absolute(f) ? f : Path.build_filename(Environment.get_current_dir(), f);
			paths += p;
			var low = p.down();
			if (!(low.has_suffix(".png") || low.has_suffix(".jpg") || low.has_suffix(".jpeg") ||
			      low.has_suffix(".gif") || low.has_suffix(".webp") || low.has_suffix(".bmp") ||
			      low.has_suffix(".svg"))) images = false;
		}
		if (this.inv.setting("layout") == "") {
			this.line(images ? ":: set layout=image" : ":: set layout=text ansi=on");
		}
		bool thumbs = this.inv.setting("layout") in new string[] { "grid", "mosaic" };
		if (images || thumbs) {
			if (thumbs) this.line(":: set files thumbs");
			foreach (var p in paths) this.send_line(Lex.escape_item(p));
		} else {
			foreach (var p in paths) {
				// a path with a line break cannot be written in the protocol
				if (p.index_of_char('\n') >= 0 || p.index_of_char('\r') >= 0)
					stderr.printf("ntrm: skipping a file with a line break in its name\n");
				else this.send_line(":: source file " + Lex.quote(p));
			}
		}
	}

	// Every line made here goes out through this: an argument (a file name,
	// a default for a field) must not be able to start a line of its own
	private void send_line(string l) {
		this.line(Lex.one_line(l));
	}

	// `--aux=FIFO': commands of other processes (background jobs). Their
	// lines never land inside a data block of the main input.
	private bool open_aux() {
		// read and write: the pipe stays open while its writers come and go
		int fd = Posix.open(this.inv.aux, Posix.O_RDWR | Posix.O_NONBLOCK);
		Posix.Stat st;
		st = Posix.Stat();
		if (fd < 0 || Posix.fstat(fd, out st) != 0 || !Posix.S_ISFIFO(st.st_mode)) {
			stderr.printf("ntrm: --aux needs a FIFO\n");
			this.status = 2;
			return false;
		}
		Sys.cloexec(fd);
		this.aux = new LineReader(fd, (l) => {
			// single commands only: a block here could not be kept apart
			if (!Lex.is_command(l)) return;
			string err;
			var c = Lex.command(l, out err);
			if (c == null || c.sentinel != "") return;
			if (this.block_end != "") this.held.add(l);
			else this.line(l);
		}, () => {});
		return true;
	}

	// watches the main input for `<<SENT' blocks
	private void main_line(string raw) {
		string l = Lex.strip_cr(raw);
		bool closed = false;
		if (this.block_end != "") {
			if (l == this.block_end) {
				this.block_end = "";
				closed = true;
			}
		} else if (Lex.is_command(l)) {
			string err;
			var c = Lex.command(l, out err);
			if (c != null) this.block_end = c.sentinel;
		}
		this.line(l);
		if (closed) {
			foreach (unowned string h in this.held.data) this.line(h);
			this.held.length = 0;
		}
	}

	private void read_fd(int fd, bool verbatim) {
		this.reader = new LineReader(fd, (l) => {
			if (verbatim) this.line(Lex.escape_item(Lex.strip_cr(l)));
			else this.main_line(l);
		}, () => this.input_end());
	}

	private bool spawn() {
		int to_fd, from_fd;
		try {
			Process.spawn_async_with_pipes(null, this.inv.cmd, child_environment(),
				SpawnFlags.SEARCH_PATH | SpawnFlags.DO_NOT_REAP_CHILD, child_setup,
				out this.child, out to_fd, out from_fd, null);
		} catch (SpawnError e) {
			stderr.printf("ntrm: %s\n", e.message);
			this.status = 127;
			return false;
		}
		Sys.cloexec(to_fd);
		Sys.cloexec(from_fd);
		this.to_child = new Writer(to_fd);
		bool eof = false;
		this.reader = new LineReader(from_fd, (l) => this.line(l), () => {
			eof = true;
			if (this.child_done) this.finish(this.status);
		});
		ChildWatch.add(this.child, (pid, st) => {
			Process.close_pid(pid);
			this.child_done = true;
			this.status = Process.if_exited(st) ? Process.exit_status(st) : 128 + Process.term_sig(st);
			this.child_gone();
			// what it printed last is read first; a background job that keeps
			// stdout open does not keep us
			if (eof) this.finish(this.status);
			else Timeout.add(200, () => { this.finish(this.status); return false; });
		});
		return true;
	}

	// an event from the screen
	public void event(Event e) {
		if (this.finished) return;
		if (this.inv.kind == Kind.EXEC) {
			this.to_child.write(e.to_string());
			return;
		}
		switch (this.inv.kind) {
		case Kind.SCRIPT:
			// the last choice or refusal decides the exit status
			if (e.name == "accept") this.status = 0;
			else if (e.name == "abort") this.status = 1;
			this.stdout_w.write(e.to_string());
			break;
		case Kind.MENU:
		case Kind.SHOW:
			if (e.name == "accept") {
				// a built-in menu has started the program: nothing to print
				for (int i = 0; i < e.values.length && this.inv.builtin == ""; i++)
					this.stdout_w.write(e.values[i] + "\n");
				this.status = 0;
			} else if (e.name == "abort") {
				this.status = 1;
			} else if (e.name == "error") {
				stderr.printf("ntrm: %s\n", e.values.length > 0 ? e.values[0] : "error");
			}
			break;
		case Kind.ASK:
			if (e.name == "answer") {
				this.status = e.to_string().contains("button=ok") ? 0 : 1;
				if (this.status == 0 && this.inv.input && e.values.length > 0)
					this.stdout_w.write(e.values[0] + "\n");
				this.finish(this.status);
			} else if (e.name == "abort") {
				this.finish(1);
			}
			break;
		default:
			break;
		}
	}

	// the screen has nothing left to show
	public void empty() {
		if (this.inv.kind != Kind.EXEC) this.finish(this.status);
	}

	// the user closed the window or element from outside
	public void dismissed() {
		if (this.inv.kind == Kind.EXEC) return;
		this.finish(this.inv.kind == Kind.SCRIPT ? this.status : 1);
	}

	public void finish(int st) {
		if (this.finished) return;
		this.finished = true;
		this.status = st;
		if (this.reader != null) this.reader.stop();
		if (this.aux != null) this.aux.stop();
		this.stdout_w.flush();
		this.done(st);
	}

	// end the child with the run
	public void kill_child() {
		if (this.child != 0 && !this.child_done) {
			Posix.kill(-(Posix.pid_t) this.child, Posix.Signal.HUP);
		}
		if (this.to_child != null) {
			this.to_child.flush();
			this.to_child.close();
		}
	}
}

// Our children: their own process group, and gone when we are
public void child_setup() {
	Posix.setsid();
	nt_die_with_parent();
}
[CCode (cname = "nt_die_with_parent")]
public extern void nt_die_with_parent();

// GL is switched off for ourselves only: `ntrm-ui' records the originals
public string[] child_environment() {
	string[] env = Environ.get();
	string? saved = Environment.get_variable("NTRM_SAVED_ENV");
	if (saved != null) {
		foreach (var kv in saved.split("\x1f")) {
			int eq = kv.index_of_char('=');
			if (eq > 0) env = Environ.set_variable(env, kv.substring(0, eq), kv.substring(eq + 1), true);
			else if (kv != "") env = Environ.unset_variable(env, kv);
		}
		env = Environ.unset_variable(env, "NTRM_SAVED_ENV");
	}
	return env;
}
