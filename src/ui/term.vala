// A terminal surface: our own pty (as gtrm), the stream filter, a VTE
// widget, a socket for events and the elements placed on the cell grid.

// see arabic.c
[CCode (cname = "nt_has_arabic")]
extern bool has_arabic([CCode (array_length_type = "int")] uint8[] s);
[CCode (cname = "nt_arabic_fonts")]
extern void arabic_fonts(Gtk.Widget w, string font);

class Vterm : Vte.Terminal {
	public unowned TermSurface surface;

	public override void size_allocate(int w, int h, int baseline) {
		this.surface.before_resize();
		base.size_allocate(w, h, baseline);
		this.surface.after_resize();
	}
}

// One connection on the event socket
class Subscriber : Object {
	private unowned TermSurface surface;
	private int fd;
	private LineReader? reader;
	public Writer writer;
	public string id = "";

	public Subscriber(TermSurface s, int fd) {
		this.surface = s;
		this.fd = fd;
		this.writer = new Writer(fd);
		this.reader = new LineReader(fd, (l) => this.line(l), () => this.surface.unsubscribe(this));
	}

	private void line(string l) {
		if (this.id != "") {
			if (l.has_prefix("=")) {
				this.surface.content(this.id, l.substring(1));
				return;
			}
			// frame updates for its own element (a pane that tmux hides
			// cannot send them through the terminal stream)
			this.surface.frame(this.id, l);
			return;
		}
		var p = l.split(" ");
		if (p.length >= 3 && p[0] == "key" && p[1] == this.surface.key) {
			this.writer.write(this.surface.press(p[2:p.length]) ? "ok\n" : "err none\n");
			this.surface.unsubscribe(this);
			return;
		}
		if (p.length == 4 && (p[0] == "sub" || p[0] == "sub2") && Lex.valid_id(p[2]) && this.surface.check(p[1], p[3])) {
			this.id = p[2];
			this.writer.write("ok\n");
			this.surface.subscribed(this);
		} else {
			this.writer.write("err refused\n");
			this.surface.unsubscribe(this);
		}
	}

	public void close() {
		this.reader.stop();
		this.writer.close();
	}

	// the reader's callbacks hold this object: let go once none is running
	public void forget() {
		this.reader = null;
	}
}

// A view on the cell grid
class Element : Gtk.Box, Host {
	public unowned TermSurface surface;
	public string id;
	public Stage screen;
	public bool keyed;
	public long row = 0;           // absolute buffer row
	public long col = 0;
	public int w = 0;              // cells; 0: the default
	public int h = 0;
	public string pos = "cursor";
	public bool replace = false;
	public bool alt = false;
	public bool keep = false;
	public bool frozen = false;
	public bool unfocus_keep = false;
	// tmux: placed where the marks with this token are on the screen
	public string anchor = "";
	public bool found = false;
	public int first_row = 0;      // of the element: the first one on screen
	public int last_row = 0;
	public int at_row = 0;         // of the screen, where first_row is
	public int at_col = 0;
	public int room = 0;           // cells up to the pane's border
	public int clip = 0;           // pixels scrolled off above
	public int full = 0;           // pixels of the whole element
	public int cut_above = 0;      // `clip=ABOVE,ROWS': a part of ROWS rows,
	public int cut_rows = 0;       // from the ABOVE-th on
	private bool modal_set = false;
	private bool modal_on = true;
	private bool focused_once = false;

	// for re-anchoring across a rewrap
	public bool anchored = false;
	public long lines = 0;
	public long offset = 0;

	public Element(TermSurface surface, string id, bool keyed) {
		Object(orientation: Gtk.Orientation.VERTICAL);
		this.surface = surface;
		this.id = id;
		this.keyed = keyed;
		this.add_css_class("element");
		this.overflow = Gtk.Overflow.HIDDEN;
		this.screen = new Stage(this, surface.config);
		this.append(this.screen);
	}

	~Element() {
		this.screen.orphan();
	}

	// used only once anchored (no layout manager): the screen keeps its size
	// and the element shows the part of it that the pane shows
	public override void measure(Gtk.Orientation o, int for_size, out int min, out int nat,
	                             out int min_base, out int nat_base) {
		this.screen.measure(o, -1, out min, out nat, null, null);
		min = 0;
		min_base = nat_base = -1;
	}

	public override void size_allocate(int width, int height, int baseline) {
		int min;
		this.screen.measure(Gtk.Orientation.VERTICAL, width, out min, null, null, null);
		var p = Graphene.Point() { x = 0, y = -this.clip };
		this.screen.allocate(width, int.max(min, int.max(this.full, height)), -1, new Gsk.Transform().translate(p));
	}

	public bool modal() {
		if (this.frozen || !this.surface.has_subscriber(this.id)) return false;
		return this.modal_set ? this.modal_on : true;
	}

	public void send_event(Event e) {
		if (e.name == "error" && !this.surface.has_subscriber(this.id)) return;
		this.surface.send(this.id, e.to_string());
	}

	public void emptied() {
		if (!this.keep) this.surface.remove_element(this, true);
		else this.freeze();
	}

	public void dismissed() {
		this.surface.send(this.id, "@dismissed 0\n");
	}

	public void host_close() {
		if (this.keep) this.freeze();
		else this.surface.remove_element(this, true);
	}

	public void freeze() {
		if (this.frozen) return;
		this.frozen = true;
		this.can_target = false;
		this.can_focus = false;
		this.remove_css_class("focused");
		this.surface.send(this.id, "@empty 0\n");
		this.surface.focus_terminal();
	}

	// left, top, right, bottom: cells between it and the terminal's edges
	public int[] edges = {};

	public void window_cmd(Cmd c) {
		var token = c.get("anchor");
		if (this.keyed && this.anchor == "" && token.length == 6) {
			this.anchor = token;
			this.layout_manager = null;   // see size_allocate
		}
		if (c.has("dock")) this.screen.report_error("dock needs a window");
		if (c.has("size")) {
			var p = c.get("size").split("x");
			if (p.length == 2) {
				this.w = int.parse(p[0]).clamp(0, 1000);
				this.h = int.parse(p[1]).clamp(0, 1000);
			}
		}
		if (c.has("pos")) {
			string was = this.pos;
			this.pos = c.get("pos");
			// hidden by tmux: the keyboard goes back to the terminal
			if (this.pos == "off") this.surface.focus_terminal();
			else if (was == "off") this.focus_it();
		}
		if (c.has("clip") && this.keyed) {
			var p = c.get("clip").split(",");
			if (p.length == 2) {
				this.cut_above = int.parse(p[0]).clamp(0, 1000);
				this.cut_rows = int.parse(p[1]).clamp(0, 1000);
				this.layout_manager = null;   // see size_allocate
			}
		}
		if (c.has("size") || c.has("pos")) this.edges = {};
		if (c.has("edges")) {
			var p = c.get("edges").split(",");
			if (p.length == 4) foreach (var s in p) this.edges += int.parse(s).clamp(0, 1000);
		}
		if (c.has("mode")) this.replace = c.get("mode") == "replace";
		if (c.has("keep")) this.keep = c.get("keep") == "on";
		if (c.has("unfocus")) this.unfocus_keep = c.get("unfocus") == "keep";
		if (c.has("modal")) {
			this.modal_set = true;
			this.modal_on = c.get("modal") == "on";
		}
		if (this.replace) this.add_css_class("replace");
		else this.remove_css_class("replace");
		this.surface.relayout();
	}

	public bool can_run() { return this.keyed; }
	public bool can_clip() { return this.keyed; }
	public int depth() { return this.surface.depth; }

	public void content_shown() {
		if (this.focused_once || !this.modal()) return;
		this.focused_once = true;
		Idle.add(() => {
			this.focus_it();
			return false;
		});
	}

	public void focus_it() {
		var v = this.screen.shown_view();
		if (v != null && !this.frozen) v.focus_view();
	}
}

public class TermSurface : Gtk.Box {
	private const int  BUF = 65536;
	// flow control: a marker after every FENCE_BYTES, reading stops while
	// FENCES of them are unanswered. VTE answers once per frame, so waiting
	// for each one would cap output at FENCE_BYTES per frame. What is queued
	// is drawn in one piece, so a program that owns the screen and redraws it
	// gets a shorter queue: more frames, less throughput.
	private const uint FENCE_BYTES = 256 * 1024;
	private const uint FENCES = 8;
	private const uint FENCES_FULL_SCREEN = 2;
	private const long MAX_WALK = 2000;
	private static int seq = 0;

	public int depth;
	public bool whole = false;   // all of the window: nothing else of us uses our directory
	internal Config config;
	internal Vterm vte = new Vterm();
	private bool arabic = false;   // some was printed: fonts that can
	private Gtk.Overlay overlay = new Gtk.Overlay();
	private string[] argv;
	private string cwd;
	public bool hold = false;
	public signal void exited(int status);
	public signal void title_changed(string title);

	private Vte.Pty? pty = null;
	private int fd = -1;
	private uint rd_src = 0;
	private uint wr_src = 0;
	private ByteArray wr_buf = new ByteArray();
	private uint8[] rd_buf = new uint8[BUF];
	private ByteArray out_buf = new ByteArray();
	private bool pty_eof = false;
	private bool paused = false;
	private uint fence_id = 0;
	private size_t since_fence = 0;
	private uint fences = 0;         // unanswered
	private long last_cols = 0;
	private long last_rows = 0;
	private long last_cw = 0;
	private long last_ch = 0;
	private Pid child = 0;
	private bool running = false;

	private Filter filter = new Filter();
	private GenericArray<Element> elements = new GenericArray<Element>();
	private GenericArray<Subscriber> subs = new GenericArray<Subscriber>();
	private long screen_top = 0;
	private bool stale = false;
	private long delta = 0;          // absolute row of the adjustment's zero
	private uint layout_id = 0;
	private uint trim_id = 0;
	private bool alt_active = false;
	private long rs_cols = 0;
	private long rs_rows = 0;
	private int64 rate_start = 0;
	private int rate_count = 0;

	internal string key = "";
	private string tty = "";
	private string? dir = null;
	private int listen_fd = -1;
	private uint listen_src = 0;
	private ulong config_sig = 0;
	private bool started = false;
	private bool dead = false;

	// Hidden until the program needs to be seen: it takes over the screen, or
	// it waits at a prompt. One that only logs, or hands a file to a graphical
	// program, never gets a window.
	public signal void needed();
	private bool hidden = false;
	private uint watch_id = 0;
	private bool printed = false;
	private bool at_line_start = true;
	private int esc_state = 0;           // in an escape sequence
	private StringBuilder tail = new StringBuilder();
	private int64 last_output = 0;
	private const int PROMPT_US = 500 * 1000;

	public void start_hidden() {
		if (this.started) return;
		this.started = true;
		this.hidden = true;
		this.spawn();
		this.watch_id = Timeout.add(100, () => {
			if (!this.printed || this.fd < 0 ||
			    get_monotonic_time() - this.last_output < PROMPT_US) return true;
			// a prompt: the line discipline still on, and either the cursor
			// left after some text or the echo off (a password)
			Posix.termios t;
			if (Posix.tcgetattr(this.fd, out t) != 0 || (t.c_lflag & Posix.ICANON) == 0) return true;
			if (this.at_line_start && (t.c_lflag & Posix.ECHO) != 0) return true;
			this.watch_id = 0;
			this.reveal();
			return false;
		});
	}

	private void reveal() {
		if (!this.hidden) return;
		this.hidden = false;
		if (this.watch_id != 0) Source.remove(this.watch_id);
		this.watch_id = 0;
		this.needed();
	}

	// what a hidden program writes: text, where it left the cursor, and
	// whether it switched to the full screen
	private void watch_output(uint8* data, size_t len) {
		this.last_output = get_monotonic_time();
		for (size_t i = 0; i < len; i++) {
			uint8 c = data[i];
			if (this.esc_state == 1) {
				this.tail.append_c((char) c);
				this.esc_state = c == '[' ? 2 : c == ']' ? 3 : 0;
			} else if (this.esc_state == 2) {
				this.tail.append_c((char) c);
				if (c >= 0x40 && c <= 0x7e) {
					this.esc_state = 0;
					string s = this.tail.str;
					if (s == "[?1049h" || s == "[?1047h" || s == "[?47h") {
						// after this read is done with
						Idle.add(() => {
							if (!this.dead) this.reveal();
							return false;
						});
					}
				} else if (this.tail.len > 16) {
					this.esc_state = 0;
				}
			} else if (this.esc_state == 3) {
				// a title or the like, up to BEL or ST
				if (c == 7) this.esc_state = 0;
				else if (c == 27) this.esc_state = 1;
			} else if (c == 27) {
				this.esc_state = 1;
				this.tail.truncate(0);
			} else if (c == '\n' || c == '\r') {
				this.at_line_start = true;
			} else if (c > 32 && c != 127) {
				this.at_line_start = false;
				this.printed = true;
			}
		}
	}

	public static string[] shell() {
		string? s = Environment.get_variable("SHELL");
		return { s != null && s != "" ? s : "/bin/sh" };
	}

	public TermSurface(string[] argv, int depth, Object config, string cwd) {
		Object(orientation: Gtk.Orientation.VERTICAL);
		this.argv = argv;
		this.depth = depth;
		this.config = (Config) config;
		this.cwd = cwd;
		this.hexpand = true;
		this.vexpand = true;
		this.add_css_class("terminal");

		this.vte.surface = this;
		this.vte.hexpand = true;
		this.vte.vexpand = true;
		this.vte.set_size(80, 24);
		this.apply_config();
		this.config_sig = this.config.changed.connect(() => this.apply_config());
		this.overlay.child = this.vte;
		this.overlay.hexpand = true;
		this.overlay.vexpand = true;
		this.overlay.overflow = Gtk.Overflow.HIDDEN;
		this.append(this.overlay);

		this.overlay.get_child_position.connect(this.child_position);
		this.vte.commit.connect(this.on_commit);
		vte_forward_title(this.vte, this);
		this.vte.vadjustment.value_changed.connect(() => this.relayout());
		this.vte.contents_changed.connect(() => {
			for (int i = 0; i < this.elements.length; i++) {
				if (this.elements[i].anchor != "") {
					this.relayout();
					return;
				}
			}
		});

		var keys = new Gtk.EventControllerKey();
		keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		keys.key_pressed.connect((val, code, state) => this.on_key(val, state));
		this.add_controller(keys);

		var click = new Gtk.GestureClick();
		click.button = 0;
		click.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		click.pressed.connect(() => {
			var m = this.modal_element();
			if (m == null) return;
			click.set_state(Gtk.EventSequenceState.CLAIMED);
			if (m.unfocus_keep) m.focus_it();
			else this.dismiss(m);
		});
		this.vte.add_controller(click);

		// the size is known once it is on screen
		this.map.connect(() => {
			if (this.started) return;
			this.started = true;
			Idle.add(() => {
				if (!this.dead) this.spawn();
				return false;
			});
		});
	}

	private void apply_config() {
		var c = this.config;
		this.filter.open = c.trust_open;
		var font = Pango.FontDescription.from_string(c.font);
		if (this.arabic) {
			arabic_fonts(this.vte, c.font);
			// VTE keeps fonts by description, whatever the map: another name,
			// of no font, tells these from the usual ones
			font.set_family((font.get_family() ?? "monospace") + ",ntrm-arabic");
		}
		this.vte.set_font(font);
		Gdk.RGBA fg = {}, bg = {};
		fg.parse("#ffffff");
		bg.parse("#000000");
		Gdk.RGBA[] pal = new Gdk.RGBA[16];
		for (int i = 0; i < 16; i++) if (!pal[i].parse(c.palette[i])) pal[i].parse("#808080");
		this.vte.set_colors(fg, bg, pal);
		this.vte.set_clear_background(false);
		this.vte.scrollback_lines = c.scrollback;
		this.vte.bold_is_bright = true;
		this.vte.enable_bidi = c.bidi;
		this.vte.scroll_on_output = false;
		this.vte.scroll_on_keystroke = true;
		this.vte.backspace_binding = Vte.EraseBinding.ASCII_DELETE; // VTE has no pty to ask
		this.vte.cursor_shape = c.cursor_shape == "ibeam" ? Vte.CursorShape.IBEAM :
			c.cursor_shape == "underline" ? Vte.CursorShape.UNDERLINE : Vte.CursorShape.BLOCK;
	}

	// ---- the pty -------------------------------------------------------

	private void spawn() {
		try {
			this.pty = new Vte.Pty.sync(Vte.PtyFlags.DEFAULT);
			this.pty.set_utf8(true);
		} catch (Error e) {
			this.fail("cannot open a pty: " + e.message);
			return;
		}
		this.fd = this.pty.get_fd();
		Sys.nonblock(this.fd);
		Sys.cloexec(this.fd);
		this.sync_size();

		uint ptn = 0;
		if (Posix.ioctl(this.fd, Linux.Termios.TIOCGPTN, &ptn) == 0) this.tty = "/dev/pts/%u".printf(ptn);
		this.serve();

		var env = child_environment();
		env = Environ.set_variable(env, "NTRM", "1", true);   // a hint only
		env = Environ.set_variable(env, "TERM", "xterm-256color", true);
		env = Environ.set_variable(env, "COLORTERM", "truecolor", true);
		// started from inside tmux, this terminal is still not one of its panes
		env = Environ.unset_variable(env, "TMUX");
		env = Environ.unset_variable(env, "TMUX_PANE");
		// the terminal can be closed before this returns, which drops this.pty
		var pty = this.pty;
		pty.spawn_async.begin(this.cwd, this.argv, env, SpawnFlags.SEARCH_PATH, null, -1, null, (obj, res) => {
			Pid pid;
			try {
				pty.spawn_async.end(res, out pid);
			} catch (Error e) {
				if (!this.dead) this.fail(e.message);
				return;
			}
			if (this.dead) {
				// nobody is left to use it: hang it up and collect it
				Posix.kill(-(Posix.pid_t) pid, Posix.Signal.HUP);
				ChildWatch.add(pid, (p, status) => Process.close_pid(p));
				return;
			}
			this.child = pid;
			this.running = true;
			// a terminal must not keep the directory it was opened in busy
			if (this.whole && Posix.chdir("/") != 0) stderr.printf("ntrm: cannot leave the directory\n");
			ChildWatch.add(pid, (p, status) => {
				Process.close_pid(p);
				this.running = false;
				if (this.dead) return;
				// what it wrote last
				if (this.fd >= 0 && !this.pty_eof) this.read_pty();
				int st = Process.if_exited(status) ? Process.exit_status(status) : 1;
				// never seen, and could not be run at all: say so
				if (this.hidden && this.printed && (st == 126 || st == 127)) {
					this.reveal();
					Timeout.add(2500, () => {
						if (!this.dead) this.exited(st);
						return false;
					});
					return;
				}
				if (!this.hold) this.exited(st);
			});
		});

		this.watch_read();
	}

	private void fail(string msg) {
		this.vte.feed(("ntrm: " + msg + "\r\n").data);
		if (!this.hold) Timeout.add(1500, () => {
			if (!this.dead) this.exited(127);
			return false;
		});
	}

	private void watch_read() {
		if (this.rd_src == 0 && !this.pty_eof && this.fd >= 0)
			this.rd_src = fd_watch(this.fd, IOCondition.IN | IOCondition.HUP | IOCondition.ERR, (f, cond) => {
				bool more = this.read_pty();
				if (!more) this.rd_src = 0;
				return more;
			});
	}

	private bool read_pty() {
		for (int i = 0; i < 8 && !this.paused; ++i) {
			var n = Posix.read(this.fd, this.rd_buf, this.rd_buf.length);
			if (n > 0) {
				// what is read counts, not what is passed on: a request is
				// held in full until its turn comes
				this.since_fence += n;
				// VTE's pty is in packet mode: every read starts with a header
				// byte; non-zero headers are control packets
				if (this.rd_buf[0] == 0 && n > 1 && this.hidden) this.watch_output((uint8*) this.rd_buf + 1, (size_t) n - 1);
				if (this.rd_buf[0] == 0 && n > 1) this.filter.filter((uint8*) this.rd_buf + 1, (size_t) n - 1, this.out_buf);
				this.check_fence();
				if (n < this.rd_buf.length) break;
				continue;
			}
			if (n < 0 && (Posix.errno == Posix.EAGAIN || Posix.errno == Posix.EINTR)) break;
			this.flush_out();
			this.pty_eof = true;
			return false;
		}
		this.flush_out();
		return !this.paused;
	}

	private void flush_out() {
		if (this.out_buf.len == 0) return;
		if (this.elements.length > 0) this.filter.mark(ActKind.SYNC, this.out_buf);
		if (!this.arabic && has_arabic(this.out_buf.data)) {
			this.arabic = true;
			this.apply_config();
		}
		this.vte.feed(this.out_buf.data);
		this.out_buf.set_size(0);
	}

	// VTE's feed() queue is unbounded: stop reading until it has caught up
	private void check_fence() {
		if (this.paused || this.since_fence < FENCE_BYTES) return;
		if (!this.filter.mark(ActKind.FENCE, this.out_buf)) return;
		this.since_fence = 0;
		if (++this.fences < (this.alt_active ? FENCES_FULL_SCREEN : FENCES)) return;
		this.paused = true;
		// should an answer get lost, go on anyway
		this.fence_id = Timeout.add(2000, () => {
			this.fence_id = 0;
			this.fences = 0;
			this.resume_read();
			return false;
		});
	}

	private void resume_read() {
		this.paused = false;
		if (this.fence_id != 0) {
			Source.remove(this.fence_id);
			this.fence_id = 0;
		}
		this.watch_read();
	}

	// keyboard input, pastes and VTE's own replies
	private void on_commit(string text, uint size) {
		if (this.dead) return;
		unowned uint8[] d = (uint8[]) text;
		d.length = (int) size;
		Action? a;
		long r, c;
		if (this.filter.on_reply(d, out a, out r, out c)) {
			this.marker(a, r, c);
			return;
		}
		this.child_write(d);
	}

	private void child_write(uint8[] d) {
		if (this.fd < 0 || d.length == 0 || this.wr_buf.len > 16 * 1024 * 1024) return;
		this.wr_buf.append(d);
		if (this.wr_src == 0 && this.write_pty())
			this.wr_src = fd_watch(this.fd, IOCondition.OUT, (f, cond) => {
				if (this.write_pty()) return true;
				this.wr_src = 0;
				return false;
			});
	}

	// true while something is left
	private bool write_pty() {
		while (this.wr_buf.len > 0) {
			var n = Posix.write(this.fd, this.wr_buf.data, this.wr_buf.len);
			if (n > 0) {
				this.wr_buf.remove_range(0, (uint) n);
				continue;
			}
			if (n < 0 && (Posix.errno == Posix.EAGAIN || Posix.errno == Posix.EINTR)) return true;
			this.wr_buf.set_size(0);
		}
		return false;
	}

	private void sync_size() {
		if (this.fd < 0) return;
		long cols = this.vte.get_column_count(), rows = this.vte.get_row_count();
		long cw = this.vte.get_char_width(), ch = this.vte.get_char_height();
		if (cols == this.last_cols && rows == this.last_rows && cw == this.last_cw && ch == this.last_ch) return;
		this.last_cols = cols;
		this.last_rows = rows;
		this.last_cw = cw;
		this.last_ch = ch;
		var ws = Linux.winsize() {
			ws_row    = (ushort) rows,
			ws_col    = (ushort) cols,
			ws_xpixel = (ushort) (cols * cw),
			ws_ypixel = (ushort) (rows * ch)
		};
		Posix.ioctl(this.fd, Linux.Termios.TIOCSWINSZ, &ws);
	}

	// ---- the event socket ----------------------------------------------

	private void serve() {
		if (this.tty == "") return;
		this.key = Runtime.new_key();
		this.filter.key = this.key;
		this.dir = Runtime.create(seq++, this.tty, this.key);
		if (this.dir == null) return;
		this.listen_fd = Sys.listen(this.dir + "/sock");
		if (this.listen_fd < 0) return;
		this.listen_src = fd_watch(this.listen_fd, IOCondition.IN, (f, cond) => {
			int c = Sys.accept(this.listen_fd);
			if (c >= 0) {
				if (this.subs.length < 4 * Limit.ELEMENTS) this.subs.add(new Subscriber(this, c));
				else Posix.close(c);
			}
			return true;
		});
	}

	internal bool check(string k, string t) {
		return k == this.key && t == this.tty;
	}

	internal bool has_subscriber(string id) {
		for (int i = 0; i < this.subs.length; i++) if (this.subs[i].id == id) return true;
		return false;
	}

	internal void send(string id, string data) {
		for (int i = 0; i < this.subs.length; i++) if (this.subs[i].id == id) this.subs[i].writer.write(data);
	}

	internal void frame(string id, string line) {
		var e = this.find(id);
		if (e == null || !Lex.is_command(line)) return;
		string err;
		var c = Lex.command(line, out err);
		if (c != null && c.name == "window") e.window_cmd(c);
	}

	// What a program shows comes over the socket too, once the terminal
	// stream has said where its element is. Lines may arrive before that
	private HashTable<string, GenericArray<string>> early =
		new HashTable<string, GenericArray<string>>(str_hash, str_equal);
	private size_t early_bytes = 0;

	internal void content(string id, string line) {
		if (this.dead) return;
		var e = this.find(id);
		if (e != null) {
			if (e.get_parent() != null) e.screen.feed(line);
			return;
		}
		for (int i = 0; i < this.elements.length; i++) if (this.elements[i].id == id) return;   // frozen
		if (this.early_bytes + line.length + 32 > Limit.APC) return;
		this.early_bytes += line.length + 32;
		if (!this.early.contains(id)) this.early[id] = new GenericArray<string>();
		this.early[id].add(line);
	}

	private void take_early(string id, Element? e) {
		var lines = this.early.take(id);
		if (lines == null) return;
		foreach (unowned string l in lines.data) {
			this.early_bytes -= l.length + 32;
			if (e != null && e.get_parent() != null && !e.frozen) e.screen.feed(l);
		}
	}

	internal void subscribed(Subscriber s) {
		var e = this.find(s.id);
		if (e != null) e.content_shown();
	}

	internal void unsubscribe(Subscriber s) {
		string id = s.id;
		s.writer.flush();
		s.close();
		// the object must outlive the callback we are in
		Idle.add(() => {
			this.subs.remove(s);
			s.forget();
			// its element may still be on its way through the terminal
			if (id != "" && this.early.contains(id)) Timeout.add_seconds(5, () => {
				if (!this.has_subscriber(id)) this.take_early(id, null);
				return false;
			});
			if (id != "" && !this.has_subscriber(id)) {
				var e = this.find(id);
				// its program is gone: a modal element goes too
				if (e != null && !e.frozen) {
					if (e.keep) e.freeze();
					else this.remove_element(e, false);
				}
			}
			return false;
		});
	}

	// ---- elements ------------------------------------------------------

	private Element? find(string id) {
		for (int i = 0; i < this.elements.length; i++)
			if (this.elements[i].id == id && !this.elements[i].frozen) return this.elements[i];
		return null;
	}

	private Element? modal_element() {
		for (int i = this.elements.length - 1; i >= 0; i--)
			if (this.elements[i].modal() && this.elements[i].alt == this.alt_active && this.elements[i].pos != "off") return this.elements[i];
		return null;
	}

	// an answer to a marker: VTE is exactly at that point of the stream
	private void marker(Action a, long r, long c) {
		long ccol, crow;
		this.vte.get_cursor_position(out ccol, out crow);
		long top = crow - (r - 1);
		bool moved = top != this.screen_top || this.stale;
		this.screen_top = top;
		this.stale = false;

		switch (a.kind) {
		case ActKind.FENCE:
			if (this.fences > 0) this.fences--;
			this.resume_read();
			break;
		case ActKind.MESSAGE:
			this.message(a.body, r, c);
			break;
		case ActKind.CLEAR:
			this.drop(this.alt_active);
			break;
		case ActKind.RESET:
			this.drop(true, true);
			this.drop(false, true);
			this.alt_active = false;
			break;
		case ActKind.SCREEN:
			if (!a.alt && a.clear_alt) this.drop(true);
			this.alt_active = a.alt;
			moved = true;
			break;
		default:
			break;
		}
		if (moved) this.relayout();
	}

	private void drop(bool alt, bool anchored = false) {
		for (int i = this.elements.length - 1; i >= 0; i--)
			if (this.elements[i].alt == alt && (anchored || this.elements[i].anchor == ""))
				this.remove_element(this.elements[i], true);
	}

	private void message(string body, long r, long c) {
		var p = body.split(";", 3);
		if (p.length != 3 || !Lex.valid_id(p[1])) return;
		bool keyed = p[0] != "" && p[0] == this.key;
		if (!keyed && !this.config.trust_open) return;
		for (int i = 0; i < p[2].length; i++) {
			char ch = p[2][i];
			if (!(ch.isalnum() || ch == '+' || ch == '/' || ch == '=')) return;
		}
		var raw = Base64.decode(p[2]);
		if (raw.length == 0) return;
		raw += 0;
		string text = (string) raw;
		if (text.has_suffix("\n")) text = text.substring(0, text.length - 1);

		var e = this.find(p[1]);
		if (e == null) {
			if (text == ":: close") return;
			int64 now = get_monotonic_time();
			if (now - this.rate_start > 1000000) {
				this.rate_start = now;
				this.rate_count = 0;
			}
			if (++this.rate_count > Limit.RATE) return;
			// make room: the oldest display-only element goes first
			if (this.elements.length >= Limit.ELEMENTS) this.remove_element(this.elements[0], true);
			e = new Element(this, p[1], keyed);
			e.alt = this.alt_active;
			e.row = this.screen_top + r - 1;
			e.col = (c - 1).clamp(0, this.vte.get_column_count() - 1);
			this.elements.add(e);
			this.overlay.add_overlay(e);
		} else if (e.keyed != keyed) {
			return; // an unkeyed request never touches a keyed element
		}
		var el = e;
		foreach (var line in text.split("\n")) {
			if (el.get_parent() == null || el.frozen) break;
			el.screen.feed(line);
		}
		this.take_early(p[1], el);
		this.relayout();
	}

	internal void remove_element(Element e, bool tell) {
		if (!this.elements.remove(e)) return;
		if (tell) this.send(e.id, "@empty 0\n");
		bool had = e.get_focus_child() != null;
		// it may be in the middle of handling its own event
		e.visible = false;
		Idle.add(() => {
			e.screen.close_all();
			if (e.get_parent() == this.overlay) this.overlay.remove_overlay(e);
			return false;
		});
		if (had) this.focus_terminal();
	}

	public void focus_terminal() {
		var m = this.modal_element();
		if (m != null) m.focus_it();
		else this.vte.grab_focus();
	}

	public new void grab_focus() {
		this.focus_terminal();
	}

	internal void dismiss(Element e) {
		var v = e.screen.shown_view();
		this.send(e.id, "abort 0 view=%s\nclosed 0\n".printf(v == null ? "main" : v.view_name));
		this.send(e.id, "@dismissed 0\n");
		this.remove_element(e, true);
	}

	// ---- placement -----------------------------------------------------

	private double view_top() {
		return this.vte.vadjustment.value + this.delta;
	}

	// screen_top (from a marker) and the adjustment agree only once VTE has
	// finished processing: work them out from the main loop
	internal void relayout() {
		if (this.elements.length == 0 || this.layout_id != 0) return;
		this.layout_id = Idle.add(() => {
			this.layout_id = 0;
			if (!this.stale) this.delta = this.screen_top - ((long) this.vte.vadjustment.upper - this.vte.get_row_count());
			this.scan_marks();
			this.overlay.queue_allocate();
			// dropping what left the scrollback waits until output pauses
			if (this.trim_id != 0) Source.remove(this.trim_id);
			this.trim_id = Timeout.add(300, () => {
				this.trim_id = 0;
				this.trim();
				return false;
			});
			return false;
		});
	}

	private void trim() {
		if (this.stale || this.alt_active) return;
		long lower = (long) this.vte.vadjustment.lower + this.screen_top -
			((long) this.vte.vadjustment.upper - this.vte.get_row_count());
		for (int i = this.elements.length - 1; i >= 0; i--) {
			var e = this.elements[i];
			if (!e.replace && e.anchor == "" && e.pos == "cursor" && !e.alt && e.h > 0 && e.row + e.h <= lower)
				this.remove_element(e, true);
		}
	}

	private void scan_marks() {
		bool any = false;
		for (int i = 0; i < this.elements.length; i++) {
			this.elements[i].found = false;
			if (this.elements[i].anchor != "") any = true;
		}
		if (!any) return;
		long rows = this.vte.get_row_count(), top = (long) Math.round(this.view_top());
		for (int r = 0; r < rows; r++) {
			size_t len;
			var t = this.vte.get_text_range_format(Vte.Format.TEXT, top + r, 0, top + r + 1, 0, out len);
			if (t == null || t.index_of_char((unichar) Limit.MARK) < 0) continue;
			this.scan_row(t, r);
		}
	}

	private void scan_row(string t, int r) {
		int i = 0, col = 0;
		unichar c;
		while (t.get_next_char(ref i, out c)) {
			if (c != Limit.MARK) {
				col += c.iszerowidth() ? 0 : c.iswide() ? 2 : 1;
				continue;
			}
			var token = new StringBuilder();
			int row = 0, n = 0;
			for (; n < 8 && t.get_next_char(ref i, out c); n++) {
				if (n < 6 && c >= 0xE100 && c < 0xE110) token.append_printf("%x", (uint) c - 0xE100);
				else if (n >= 6 && c >= 0xE200 && c < 0xE210) row = row * 16 + (int) c - 0xE200;
				else break;
			}
			if (n == 8) this.place(token.str, row, r, col, t.substring(i));
			col += 9;
		}
	}

	private void place(string token, int row, int r, int col, string rest) {
		for (int k = 0; k < this.elements.length; k++) {
			var e = this.elements[k];
			if (e.anchor != token) continue;
			if (!e.found) {
				e.found = true;
				e.first_row = e.last_row = row;
				e.at_row = r;
				e.at_col = col;
				e.room = int.MAX;
				// a pane to the right starts with a border: stop before it
				int i = 0, x = col + 9;
				unichar c;
				while (rest.get_next_char(ref i, out c)) {
					if (c == 0x2502 || c == 0x2503) {
						e.room = x - col;
						break;
					}
					x += c.iswide() ? 2 : 1;
				}
			} else if (r - e.at_row == row - e.first_row && col == e.at_col) {
				e.last_row = row;
			}
		}
	}

	private bool child_position(Gtk.Widget widget, out Gdk.Rectangle a) {
		a = { 0, 0, 1, 1 };
		var e = widget as Element;
		if (e == null) return false;
		int cw = (int) this.vte.get_char_width(), ch = (int) this.vte.get_char_height();
		int cols = (int) this.vte.get_column_count(), rows = (int) this.vte.get_row_count();
		int m1, n1, m2, n2;
		e.measure(Gtk.Orientation.HORIZONTAL, -1, out m1, out n1, null, null);
		// a full cover does not depend on where the screen starts: it stays
		// up while a resize is being worked out
		bool show = e.alt == this.alt_active && (e.replace || !this.stale) && e.pos != "off";
		if (e.found) {
			int w = e.w > 0 ? int.min(e.w, cols) : cols;
			w = int.max(1, int.min(int.min(w, e.room), cols - e.at_col));
			a = { e.at_col * cw, e.at_row * ch, w * cw, (e.last_row - e.first_row + 1) * ch };
			e.clip = e.first_row * ch;
			e.full = e.h * ch;
			e.queue_allocate();
			show = e.alt == this.alt_active && !this.stale;
		} else if (e.edges.length == 4 && e.pos != "off") {
			int x = e.edges[0] * cw, y = e.edges[1] * ch;
			int x2 = e.edges[2] > 0 ? (cols - e.edges[2]) * cw : this.vte.get_width();
			int y2 = e.edges[3] > 0 ? (rows - e.edges[3]) * ch : this.vte.get_height();
			a = { x, y, x2 - x, y2 - y };
			show = e.alt == this.alt_active;
		} else if (e.replace) {
			a = { 0, 0, this.vte.get_width(), this.vte.get_height() };
		} else {
			// anchored and left behind: nowhere without its marks
			if (e.anchor != "" && (e.frozen || e.pos == "cursor")) show = false;
			int w = e.w > 0 ? int.min(e.w, cols) : cols;
			int h = e.h > 0 ? int.min(e.h, rows) : int.max(int.min(rows, 6), rows * 2 / 5);
			int col = (int) e.col, y;
			var p = e.pos.split(",");
			if (e.pos == "top") {
				col = 0;
				y = 0;
			} else if (e.pos == "bottom") {
				col = 0;
				y = (rows - h) * ch;
			} else if (p.length == 2) {
				col = int.parse(p[0]);
				y = int.parse(p[1]).clamp(-10000, 10000) * ch;
			} else {
				y = (int) Math.round((e.row - this.view_top()) * ch);
			}
			col = col.clamp(0, int.max(0, cols - w));
			a = { col * cw, y, w * cw, h * ch };
			if (e.cut_rows > 0) {
				e.clip = e.cut_above * ch;
				e.full = e.cut_rows * ch;
				e.queue_allocate();
			}
			// a fixed place does not depend on where the screen starts either
			if (e.pos == "top" || e.pos == "bottom" || p.length == 2) show = e.alt == this.alt_active;
			if (y >= rows * ch || y + h * ch <= 0) show = false;
		}
		// an element is never smaller than its cells allow, and clips
		if (a.width < 1 || a.height < 1) show = false;
		a.width = int.max(a.width, 1);
		a.height = int.max(a.height, 1);
		e.measure(Gtk.Orientation.VERTICAL, a.width, out m2, out n2, null, null);
		if (!show) a.y = -100000;
		return true;
	}

	// ---- rewrap (gtrm): keep elements on their logical line -------------

	// asked for the same rows once per element: kept during one pass
	private HashTable<int64?, bool> wrapped = new HashTable<int64?, bool>(int64_hash, int64_equal);

	private bool soft_wrapped(long row) {
		bool known;
		if (this.wrapped.lookup_extended(row, null, out known)) return known;
		size_t len;
		var t = this.vte.get_text_range_format(Vte.Format.TEXT, row, 0, row + 1, 0, out len);
		bool on = t != null && !t.has_suffix("\n");
		this.wrapped[row] = on;
		return on;
	}

	private long line_start(long row) {
		long lim = row - MAX_WALK;
		while (row > lim && row > 0 && this.soft_wrapped(row - 1)) --row;
		return row;
	}

	private long line_end(long row) {
		long lim = row + MAX_WALK;
		while (row < lim && this.soft_wrapped(row)) ++row;
		return row;
	}

	internal void before_resize() {
		this.rs_cols = this.vte.get_column_count();
		this.rs_rows = this.vte.get_row_count();
		if (this.elements.length == 0 || this.alt_active) return;
		this.wrapped.remove_all();
		long ccol, crow;
		this.vte.get_cursor_position(out ccol, out crow);
		long cs = this.line_start(crow);
		for (int i = 0; i < this.elements.length; i++) {
			var e = this.elements[i];
			e.anchored = false;
			if (e.alt) continue;
			long ls = this.line_start(e.row), k = 0;
			if (ls <= cs) {
				for (long r = ls; r < cs && k < MAX_WALK; ++r) if (!this.soft_wrapped(r)) ++k;
			} else {
				for (long r = cs; r < ls && -k < MAX_WALK; ++r) if (!this.soft_wrapped(r)) --k;
			}
			e.lines = k;
			e.offset = e.col + (e.row - ls) * this.rs_cols;
			e.anchored = true;
		}
		this.wrapped.remove_all();
	}

	internal void after_resize() {
		long cols = this.vte.get_column_count(), rows = this.vte.get_row_count();
		if (cols == this.rs_cols && rows == this.rs_rows) return;
		this.sync_size();
		if (this.elements.length == 0) return;
		if (cols != this.rs_cols && !this.alt_active) {
			long ccol, crow;
			this.vte.get_cursor_position(out ccol, out crow);
			long cs = this.line_start(crow);
			for (int i = this.elements.length - 1; i >= 0; i--) {
				var e = this.elements[i];
				if (e.alt || !e.anchored) continue;
				long s = cs;
				if (e.lines >= 0) {
					for (long k = 0; k < e.lines; ++k) s = this.line_start(s - 1);
				} else {
					for (long k = 0; k < -e.lines; ++k) s = this.line_end(s) + 1;
				}
				long span = this.line_end(s) - s;
				long dr = long.min(e.offset / cols, span);
				e.row = s + dr;
				e.col = (e.offset - dr * cols).clamp(0, cols - 1);
			}
			this.wrapped.remove_all();
		}
		// hidden until VTE reports where the screen now starts
		this.stale = true;
		if (!this.filter.mark(ActKind.SYNC, this.out_buf)) this.stale = false;
		else this.flush_out();
		Idle.add(() => {
			this.relayout();
			return false;
		});
	}

	// ---- keys ----------------------------------------------------------

	private void cycle_focus() {
		var stops = new GenericArray<Element>();
		for (int i = 0; i < this.elements.length; i++)
			if (!this.elements[i].frozen && this.elements[i].alt == this.alt_active) stops.add(this.elements[i]);
		if (stops.length == 0) return;
		int at = -1;
		for (int i = 0; i < stops.length; i++) if (stops[i].get_focus_child() != null) at = i;
		foreach (unowned Element e in stops.data) e.remove_css_class("focused");
		if (at + 1 < stops.length) {
			stops[at + 1].add_css_class("focused");
			stops[at + 1].focus_it();
		} else {
			this.vte.grab_focus();
		}
	}

	// the element that has the keyboard
	private Element? focused_element(out Gtk.Widget? focus) {
		focus = this.get_root() == null ? null : this.get_root().get_focus();
		Element? e = null;
		for (var w = focus; w != null && w != this; w = w.get_parent())
			if (w is Element && ((Element) w).surface == this) e = (Element) w;
		return e;
	}

	// The first of `keys' that means something to the element that has the
	// keyboard. The program in the terminal itself never gets any
	internal bool press(string[] keys) {
		Gtk.Widget? focus;
		var e = this.focused_element(out focus);
		if (e == null && focus == null) e = this.modal_element();
		var v = e == null || e.frozen || e.pos == "off" ? null : e.screen.shown_view();
		if (v == null) return false;
		foreach (var k in keys) if (v.press_from_outside(k.down())) return true;
		return false;
	}

	private bool on_key(uint val, Gdk.ModifierType state) {
		bool ctrl  = (state & Gdk.ModifierType.CONTROL_MASK) != 0;
		bool shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
		Gtk.Widget? focus;
		var e = this.focused_element(out focus);

		if (ctrl && shift && val == Gdk.Key.Escape) {
			var t = e ?? this.modal_element();
			if (t != null) this.dismiss(t);
			return true;
		}
		if (ctrl && shift && (val == Gdk.Key.O || val == Gdk.Key.o)) {
			this.cycle_focus();
			return true;
		}
		// the rest only when the terminal itself has the keyboard
		if (focus != this.vte) return false;
		if (ctrl && (val == Gdk.Key.plus || (shift && val == Gdk.Key.Page_Up))) {
			this.vte.font_scale = this.vte.font_scale * 1.1;
		} else if (ctrl && (val == Gdk.Key.minus || (shift && val == Gdk.Key.Page_Down))) {
			this.vte.font_scale = this.vte.font_scale / 1.1;
		} else if (ctrl && val == Gdk.Key.equal) {
			this.vte.font_scale = 1.0;
		} else if (ctrl && (val == Gdk.Key.C)) {
			this.vte.copy_clipboard_format(Vte.Format.TEXT);
			return true;
		} else if (ctrl && val == Gdk.Key.H) {
			this.vte.copy_clipboard_format(Vte.Format.HTML);
			return true;
		} else if (ctrl && val == Gdk.Key.V) {
			this.vte.paste_clipboard();
			return true;
		} else {
			return false;
		}
		Idle.add(() => {
			this.sync_size();
			this.relayout();
			return false;
		});
		return true;
	}

	// ---- the end -------------------------------------------------------

	public void shutdown() {
		if (this.dead) return;
		this.dead = true;
		if (this.config_sig != 0) SignalHandler.disconnect(this.config, this.config_sig);
		for (int i = this.elements.length - 1; i >= 0; i--) {
			this.elements[i].screen.close_all();
			this.elements[i].screen.orphan();
		}
		for (int i = 0; i < this.subs.length; i++) {
			this.subs[i].writer.write("closed 0\n@dismissed 0\n@empty 0\n");
			this.subs[i].writer.flush();
			this.subs[i].close();
		}
		if (this.listen_src != 0) Source.remove(this.listen_src);
		if (this.listen_fd >= 0) Posix.close(this.listen_fd);
		if (this.rd_src != 0) Source.remove(this.rd_src);
		if (this.wr_src != 0) Source.remove(this.wr_src);
		if (this.fence_id != 0) Source.remove(this.fence_id);
		if (this.layout_id != 0) Source.remove(this.layout_id);
		if (this.trim_id != 0) Source.remove(this.trim_id);
		if (this.watch_id != 0) Source.remove(this.watch_id);
		this.watch_id = 0;
		this.layout_id = this.trim_id = 0;
		this.rd_src = this.wr_src = this.fence_id = this.listen_src = 0;
		if (this.dir != null) Runtime.remove(this.dir, this.tty);
		if (this.running) Posix.kill(-(Posix.pid_t) this.child, Posix.Signal.HUP);
		this.pty = null;   // closes the master
		this.fd = -1;
	}
}

// (compat.c: the call differs between VTE releases)
[CCode (cname = "nt_vte_forward_title")]
extern void vte_forward_title(Vte.Terminal vte, Object owner);
