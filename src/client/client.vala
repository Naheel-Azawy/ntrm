// The inline host, seen from the program: reserve rows, send the protocol as
// escape sequences, pass the events back. GLib only.

class Relay {
	private const int CHUNK = 64 * 1024;

	private Invocation inv;
	private Session session;
	private MainLoop loop = new MainLoop();
	private string dir;
	private string key;
	private string term_tty;          // the ntrm terminal's pty
	private bool tmux;
	private Tmux.Info? pane = null;
	private int tty = -1;
	private string id;
	private bool display_only;

	private int sock = -1;
	private bool direct = false;   // the terminal takes content over the socket
	private LineReader? from_term = null;
	private EventReader events = new EventReader();
	private Writer? to_term = null;

	private GenericArray<string> pending = new GenericArray<string>();
	private int pending_bytes = 0;
	private uint flush_id = 0;
	private string sentinel = "";     // inside a data block
	private bool input_done = false;
	private int item_lines = 0;

	// geometry asked for by options or `:: window'
	private string size = "";
	private string pos = "cursor";
	private string mode = "float";
	private bool keep = false;

	private bool open = false;
	private int rows_used = 0;        // rows reserved
	private bool added_line = false;
	private int back_col = 1;
	private Pid follow_pid = 0;
	private LineReader? follow = null;
	private int follow_in = -1;
	private uint follow_id = 0;
	private bool hidden = false;
	private bool put_away = false;    // the script hid it (`:: window pos=off')
	private string anchor = "";       // tmux: names this element's marks
	public int status = 0;

	public Relay(Invocation inv, string dir, string key, string term_tty, bool tmux) {
		this.inv = inv;
		this.dir = dir;
		this.key = key;
		this.term_tty = term_tty;
		this.tmux = tmux;
		this.id = inv.id != "" ? inv.id : "c%d.%u".printf((int) Posix.getpid(), Random.int_range(0, 1 << 30));
		// one image, or anything with --keep: printed, then we are done
		this.display_only = inv.kind == Kind.SHOW && !inv.modal && !inv.hold &&
			(inv.files.length == 1 || inv.setting("keep") == "on");
		this.size = inv.setting("size");
		this.pos = inv.setting("pos", "cursor");
		this.mode = inv.setting("mode", "float");
		this.keep = inv.setting("keep") == "on";
		// in tmux only an element in the text flow can stay behind: one at a
		// fixed place would cover the screen until tmux ends
		if (tmux && (this.pos != "cursor" || this.mode == "replace")) this.display_only = false;
	}

	public int run() {
		this.tty = Posix.open(this.inv.tty != "" ? this.inv.tty : "/dev/tty", Posix.O_RDWR | Posix.O_NOCTTY);
		if (this.tty < 0) {
			stderr.printf("ntrm: no terminal\n");
			return 2;
		}
		Sys.cloexec(this.tty);
		if (!this.display_only && !this.subscribe()) {
			stderr.printf("ntrm: the terminal refused the connection\n");
			return 2;
		}
		this.session = new Session(this.inv);
		this.session.line.connect((l) => this.line(l));
		this.session.done.connect((st) => {
			this.status = st;
			this.end();
		});
		this.session.input_end.connect(() => {
			this.input_done = true;
			if (this.display_only) {
				this.flush();
				this.status = 0;
				this.end();
			}
		});
		bool ran = false;
		Sys.on_signal(Posix.Signal.INT);
		Sys.on_signal(Posix.Signal.TERM);
		Sys.on_signal(Posix.Signal.HUP);
		uint poll = Timeout.add(100, () => {
			int sig = Sys.got_signal();
			if (sig != 0) this.session.finish(128 + sig);
			return true;
		});
		Idle.add(() => {
			if (!this.session.start()) {
				this.status = this.session.status;
				this.loop.quit();
			}
			return false;
		});
		if (!ran) this.loop.run();
		Source.remove(poll);
		return this.status;
	}

	private bool subscribe() {
		// a terminal started before an update knows the first form only
		this.direct = this.connect_as("sub2");
		return this.direct || this.connect_as("sub");
	}

	private bool connect_as(string verb) {
		if (this.sock >= 0) Posix.close(this.sock);
		this.sock = Sys.connect(this.dir + "/sock");
		if (this.sock < 0) return false;
		string hello = "%s %s %s %s\n".printf(verb, this.key, this.id, this.term_tty);
		if (Posix.write(this.sock, hello, hello.length) != hello.length) return false;
		var got = new StringBuilder();
		uint8 c = 0;
		while (got.len < 64 && Posix.read(this.sock, &c, 1) == 1 && c != '\n') got.append_c((char) c);
		if (got.str != "ok") return false;
		this.to_term = new Writer(this.sock);   // makes the socket non-blocking
		this.from_term = new LineReader(this.sock, (l) => this.event_line(l), () => {
			// the terminal is gone
			this.open = false;
			this.session.finish(1);
		});
		return true;
	}

	private void event_line(string l) {
		var e = this.events.feed(l);
		if (e == null) return;
		if (e.name == "@empty") {
			this.release();
			this.session.empty();
		} else if (e.name == "@dismissed") {
			this.session.dismissed();
		} else {
			this.session.event(e);
		}
	}

	// ---- lines to the terminal -----------------------------------------

	// keeps frame keys for ourselves: the reservation must match them
	private string? filter_line(string raw) {
		string l = Lex.strip_cr(raw);
		if (this.sentinel != "") {
			if (l == this.sentinel) this.sentinel = "";
			return l;
		}
		if (!Lex.is_command(l)) {
			this.item_lines++;
			return l;
		}
		string err;
		var c = Lex.command(l, out err);
		if (c == null) return l;
		if (c.sentinel != "") {
			this.sentinel = c.sentinel;
			return l;
		}
		if (c.name != "window") return l;
		// hiding and showing again go over the socket, in order with the lines
		// before: a program may be about to use the terminal
		if (c.has("pos") && this.open && (c.get("pos") == "off" || this.put_away)) {
			this.flush();
			this.put_away = c.get("pos") == "off";
			// the pane may have moved or changed its size meanwhile
			if (this.tmux && !this.put_away) this.show_again();
			else this.send_frame(":: window pos=" + Lex.word(this.put_away ? "off" : c.get("pos")));
			return null;
		}
		if (c.has("size")) this.size = c.get("size");
		if (c.has("pos")) this.pos = c.get("pos");
		// a held element on screen is moved over the socket: nothing has to
		// be written to the terminal, where its program is drawing
		if (this.inv.hold && this.open) {
			this.move(c);
			return null;
		}
		if (c.has("mode")) this.mode = c.get("mode");
		if (c.has("keep")) this.keep = c.get("keep") == "on";
		var b = new StringBuilder(":: window");
		bool any = false;
		c.kv.foreach((k, v) => {
			if (k == "size" || k == "pos") return;
			// in a tmux pane a full cover is a float of the pane's size: the
			// terminal, which knows no panes, would cover all of them
			if (this.tmux && k == "mode" && v == "replace") return;
			b.append_printf(" %s=%s", k, Lex.quote(v));
			any = true;
		});
		return any ? b.str : null;
	}

	private void move(Cmd c) {
		var l = new StringBuilder(":: window");
		if (c.has("size")) l.append(" size=").append(Lex.word(this.size));
		var p = this.pos.split(",");
		if (c.has("pos") && p.length == 2) {
			int x = int.parse(p[0]), y = int.parse(p[1]);
			if (this.tmux) {
				x += this.pane.left;
				y += this.pane.top;
			}
			l.append_printf(" pos=%d,%d", x, y);
		}
		if (c.has("clip")) l.append(" clip=").append(Lex.word(c.get("clip")));
		this.send_frame(l.str);
	}

	private void line(string l) {
		var f = this.filter_line(l);
		if (f == null) return;
		this.pending.add(f);
		this.pending_bytes += f.length + 1;
		// a list is shown when it is complete: do not wake the terminal before
		// a display-only run sends once, when its input is complete
		if (this.pending_bytes >= CHUNK && !this.display_only) this.flush();
		else if (this.flush_id == 0 && !this.display_only) this.flush_id = Timeout.add(this.direct ? 3 : 16, () => {
			if (this.direct && this.sentinel != "") return true;
			this.flush_id = 0;
			this.flush();
			return false;
		});
	}

	private void flush() {
		if (this.flush_id != 0) Source.remove(this.flush_id);
		this.flush_id = 0;
		if (this.pending.length == 0) return;
		var lines = new GenericArray<string>();
		bool first = !this.open;
		if (first) this.reserve(lines);
		foreach (unowned string l in this.pending.data) lines.add(l);
		this.pending.length = 0;
		this.pending_bytes = 0;

		// only what creates the element has to go through the terminal, which
		// takes a frame or two, and which tmux cuts off for a hidden pane
		int next = 0;
		if (this.direct) {
			if (first) {
				var head = new StringBuilder();
				while (next < lines.length && head.len < CHUNK) head.append(lines[next++]).append_c('\n');
				this.send(head.str);
			}
			var rest = new StringBuilder();
			for (; next < lines.length; next++) rest.append_c('=').append(lines[next]).append_c('\n');
			if (rest.len > 0) this.to_term.write(rest.str);
			return;
		}

		var chunk = new StringBuilder();
		foreach (unowned string l in lines.data) {
			chunk.append(l).append_c('\n');
			if (chunk.len >= CHUNK) {
				this.send(chunk.str);
				chunk.truncate(0);
			}
		}
		if (chunk.len > 0) this.send(chunk.str);
	}

	private void write_tty(string s) {
		size_t done = 0;
		while (done < s.length) {
			var n = Posix.write(this.tty, (uint8*) s + done, s.length - done);
			if (n <= 0 && Posix.errno != Posix.EINTR && Posix.errno != Posix.EAGAIN) return;
			if (n > 0) done += n;
		}
	}

	private void send(string text) {
		string seq = "\x1b_ntrm;%s;%s;%s\x1b\\".printf(this.key, this.id, Base64.encode(text.data));
		this.write_tty(this.tmux ? Tmux.wrap(seq) : seq);
	}

	// a frame update, over the socket: tmux drops what a hidden pane prints
	private void send_frame(string l) {
		if (this.to_term != null) this.to_term.write(l + "\n");
	}

	// ---- space ---------------------------------------------------------

	private void terminal_size(out int cols, out int rows, out int cw, out int ch) {
		var ws = Linux.winsize();
		Posix.ioctl(this.tty, Linux.Termios.TIOCGWINSZ, &ws);
		cols = ws.ws_col > 0 ? ws.ws_col : 80;
		rows = ws.ws_row > 0 ? ws.ws_row : 24;
		cw = ws.ws_xpixel >= cols ? ws.ws_xpixel / cols : 9;
		ch = ws.ws_ypixel >= rows ? ws.ws_ypixel / rows : 18;
	}

	private void element_size(out int w, out int h) {
		int cols, rows, cw, ch;
		this.terminal_size(out cols, out rows, out cw, out ch);
		w = cols;
		h = int.max(10, rows * 2 / 5);
		var p = this.size.split("x");
		if (p.length == 2 && int.parse(p[0]) > 0 && int.parse(p[1]) > 0) {
			w = p[0].has_suffix("%") ? cols * int.parse(p[0]).clamp(1, 100) / 100 : int.parse(p[0]);
			h = p[1].has_suffix("%") ? rows * int.parse(p[1]).clamp(1, 100) / 100 : int.parse(p[1]);
		} else if (this.inv.kind == Kind.ASK) {
			h = 8;
		} else if (this.inv.kind == Kind.SHOW && this.inv.files.length == 1) {
			int iw, ih;
			if (image_size(this.inv.files[0], out iw, out ih)) {
				int max_h = rows * 3 / 5;
				double scale = double.min(1.0, double.min((double) (cols * cw) / iw, (double) (max_h * ch) / ih));
				w = (int) Math.ceil(iw * scale / cw) + 1;
				h = (int) Math.ceil(ih * scale / ch) + 1;
			}
		} else if (this.inv.kind == Kind.MENU && this.input_done && this.inv.setting("preview") == "" &&
		           this.inv.setting("layout", "list") == "list") {
			h = int.min(h, this.item_lines * 2 + 4);
		} else if (this.display_only) {
			// rows of a list or table are taller than lines of text
			bool text = this.inv.setting("layout", "text") == "text";
			h = int.min(text ? this.item_lines + 3 : this.item_lines * 2 + 5, rows * 3 / 5);
		}
		w = w.clamp(8, cols);
		h = h.clamp(1, int.max(1, rows - 1));
	}

	// takes rows below the cursor, as fzf does; `lines' gets the frame command
	private void reserve(GenericArray<string> lines) {
		this.open = true;
		int w, h;
		this.element_size(out w, out h);
		bool in_flow = this.mode != "replace" && this.pos == "cursor";
		int row = 1, col = 1;
		if (in_flow) {
			bool known = Tty.cursor(this.tty, out row, out col);
			this.added_line = known && col > 1;
			this.back_col = col;
			var s = new StringBuilder(this.added_line ? "\n" : "");
			for (int i = 1; i < h; i++) s.append_c('\n');
			if (h > 1) s.append_printf("\x1b[%dA", h - 1);
			s.append("\r");
			this.write_tty(s.str);
			this.rows_used = h;
		}
		string frame = ":: window size=%dx%d".printf(w, h);
		if (this.tmux) {
			// the outer terminal does not see panes: place in its cells
			if (in_flow) {
				Tty.cursor(this.tty, out row, out col);
				this.anchor = "%06x".printf((uint) Random.int_range(0, 1 << 24));
				frame += " anchor=" + this.anchor;
				// what stays behind is placed by its marks alone
				if (!this.display_only) frame += " pos=%d,%d".printf(this.pane.left, this.pane.top + row - 1);
			} else if (this.mode == "replace") {
				if (this.pane.cols == 0) Tmux.shown_on(this.term_tty, this.pane);
				frame = ":: window size=%dx%d pos=%d,%d".printf(this.pane.width, this.pane.height, this.pane.left, this.pane.top) + this.edges();
			} else {
				var p = this.pos.split(",");
				int x = p.length == 2 ? int.parse(p[0]) : 0;
				int y = p.length == 2 ? int.parse(p[1]) : this.pos == "bottom" ? this.pane.height - h : 0;
				frame += " pos=%d,%d".printf(this.pane.left + x, this.pane.top + y);
			}
			// stays when another pane is clicked, as a cover does
			if (this.mode == "replace") lines.add(":: window mode=float unfocus=keep");
			if (!this.display_only) this.follow_tmux();
		} else if (this.pos != "cursor") {
			frame += " pos=" + Lex.word(this.pos);
		}
		lines.add(frame);
		// held for another program, which keeps the keyboard
		if (this.inv.hold) lines.add(":: window modal=off");
		// relative names mean our directory, not the one of the terminal
		if (this.inv.kind != Kind.SHOW && this.inv.setting("base") == "")
			lines.add(":: set base=" + Lex.quote(Environment.get_current_dir()));
		if (this.inv.id != "" && this.inv.kind == Kind.SHOW) lines.add(":: clear");
	}

	private void release() {
		if (!this.open) return;
		this.open = false;
		if (this.rows_used > 0) {
			if (this.keep || this.display_only) {
				var s = new StringBuilder();
				for (int i = 0; i < this.rows_used; i++) {
					if (this.anchor != "") s.append(this.mark(i));
					s.append_c('\n');
				}
				this.write_tty(s.str);
			} else {
				this.write_tty("\r\x1b[J");
				if (this.added_line) this.write_tty("\x1b[A\x1b[%dC".printf(this.back_col - 1));
			}
		}
		this.rows_used = 0;
	}

	// Invisible private-use characters at the start of each row the element
	// covers: our token and the row. tmux scrolls, hides and redraws them with
	// the pane, and the terminal puts the element where it finds them.
	private string mark(int row) {
		var b = new StringBuilder("\r\x1b[8m");
		b.append_unichar(Limit.MARK);
		for (int i = 0; i < this.anchor.length; i++)
			b.append_unichar(0xE100 + this.anchor[i].xdigit_value());
		b.append_unichar(0xE200 + ((row >> 4) & 15));
		b.append_unichar(0xE200 + (row & 15));
		b.append("\x1b[28m");
		return b.str;
	}

	// ---- tmux ----------------------------------------------------------

	private void follow_tmux() {
		if (this.follow_pid != 0) return;
		int out_fd;
		try {
			// attach refuses to nest while $TMUX is set: name the socket
			var env = Environ.unset_variable(Environ.get(), "TMUX");
			string server = (Environment.get_variable("TMUX") ?? "").split(",")[0];
			Process.spawn_async_with_pipes(null,
				{ "tmux", "-S", server, "-C", "attach", "-f", "ignore-size,no-output,read-only", "-t", this.pane.session },
				// a direct child: without DO_NOT_REAP_CHILD GLib forks twice, and
				// "die with the parent" may then fire when the middle one exits
				env, SpawnFlags.SEARCH_PATH | SpawnFlags.STDERR_TO_DEV_NULL | SpawnFlags.DO_NOT_REAP_CHILD,
				child_setup, out this.follow_pid, out this.follow_in, out out_fd, null);
			ChildWatch.add(this.follow_pid, (p, st) => {
				Process.close_pid(p);
				this.follow_pid = 0;   // the number may be another process's now
			});
		} catch (SpawnError e) {
			return;
		}
		Sys.cloexec(this.follow_in);
		Sys.cloexec(out_fd);
		this.follow = new LineReader(out_fd, (l) => {
			if (l.has_prefix("%layout-change") || l.has_prefix("%window-pane-changed") ||
			    l.has_prefix("%session-window-changed") || l.has_prefix("%client-session-changed") ||
			    l.has_prefix("%pane-mode-changed")) this.moved_soon();
			else if (l.has_prefix("%exit")) this.session.finish(1);
		}, () => {
			if (this.open) this.session.finish(1);
		});
	}

	private void moved_soon() {
		if (this.follow_id != 0) return;
		this.follow_id = Timeout.add(40, () => {
			this.follow_id = 0;
			this.moved();
			return false;
		});
	}

	// How far a cover of the whole pane is from the edges of the terminal. When
	// that changes its size the cover follows at once; tmux tells us later
	private string edges() {
		if (this.mode != "replace" || this.pane.cols == 0) return "";
		return " edges=%d,%d,%d,%d".printf(this.pane.left, this.pane.top,
			int.max(0, this.pane.cols - this.pane.left - this.pane.width),
			int.max(0, this.pane.rows - this.pane.top - this.pane.height));
	}

	private void show_again() {
		this.hidden = true;   // so that moved() sends the place in any case
		this.moved();
		if (this.hidden) this.send_frame(":: window pos=off");
	}

	private void moved() {
		if (!this.open || this.put_away) return;
		var now = Tmux.query();
		if (now == null) return;
		bool shown = now.visible && Tmux.shown_on(this.term_tty, now);
		if (!shown) {
			if (!this.hidden) this.send_frame(":: window pos=off");
			this.hidden = true;
			return;
		}
		int dx = now.left - this.pane.left, dy = now.top - this.pane.top;
		if (!this.hidden && dx == 0 && dy == 0 && now.width == this.pane.width && now.height == this.pane.height &&
		    now.cols == this.pane.cols && now.rows == this.pane.rows) return;
		int row, col, w, h;
		this.element_size(out w, out h);
		Tty.cursor(this.tty, out row, out col);
		w = int.min(w, now.width);
		h = int.min(h, now.height);
		if (this.mode == "replace") {
			w = now.width;
			h = now.height;
		}
		int x = 0, y = this.mode == "replace" ? 0 : int.min(row - 1, now.height - h);
		// a place that was asked for stays, relative to the pane
		var at = this.pos.split(",");
		if (this.mode != "replace" && at.length == 2) {
			x = int.parse(at[0]);
			y = int.parse(at[1]);
		}
		this.pane = now;
		this.hidden = false;
		this.send_frame(":: window size=%dx%d pos=%d,%d".printf(w, h, now.left + x, now.top + y) + this.edges());
	}

	// ---- the end -------------------------------------------------------

	private void end() {
		if (this.flush_id != 0 || this.pending.length > 0) this.flush();
		if (this.open && !this.display_only) {
			// both ways: whichever arrives first finds the element
			if (this.direct) {
				this.to_term.write("=:: close\n");
				this.to_term.flush();
			}
			this.send(":: close\n");
		}
		this.release();
		if (this.follow_pid != 0) {
			Posix.kill((Posix.pid_t) this.follow_pid, Posix.Signal.TERM);
		}
		if (this.follow != null) this.follow.stop();
		this.session.kill_child();
		this.loop.quit();
	}

	public void set_pane(Tmux.Info? p) {
		this.pane = p;
	}
}
