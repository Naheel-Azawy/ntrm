// Parts a view makes on demand: preview pane and dialog.

class Preview : Gtk.Box {
	private unowned View view;
	private bool as_term;
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();
	private Gtk.TextView? tv = null;
	private Gtk.Picture? pic = null;
	private TermSurface? term = null;
	private Subprocess? proc = null;
	private Cancellable? cancel = null;
	private uint timeout_id = 0;
	private string last = "";
	private Gtk.Label info;     // what the command says about the item
	private uint wait_id = 0;
	private const int CAP = 1024 * 1024;

	public Preview(View view, bool as_term) {
		Object(orientation: Gtk.Orientation.VERTICAL);
		this.view = view;
		this.as_term = as_term && view.screen.host.depth() < Limit.DEPTH;
		this.add_css_class("preview");
		if (!this.as_term) {
			this.info = label("", "info");
			this.info.visible = false;
			this.info.wrap = true;
			this.info.wrap_mode = Pango.WrapMode.WORD_CHAR;
			this.append(this.info);
			this.sw.vexpand = true;
			this.sw.hexpand = true;
			this.append(this.sw);
		}
	}

	public void show_value(string[] argv, string cwd) {
		if (argv.length == 0 || !this.view.screen.host.can_run()) return;
		string sig = string.joinv("\x1f", argv) + cwd;
		if (sig == this.last) return;
		this.last = sig;
		if (this.as_term) {
			// one terminal, reused while the previewer keeps up
			if (this.term != null) {
				this.remove(this.term);
				this.term.shutdown();
			}
			this.term = new TermSurface(argv, this.view.screen.host.depth() + 1, this.view.screen.config, cwd);
			this.term.hold = true;
			this.term.can_focus = false;
			this.append(this.term);
			return;
		}
		this.stop_proc();
		var l = new SubprocessLauncher(SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_MERGE);
		l.set_environ(Environ.set_variable(child_environment(), "NTRM_PREVIEW", "1", true));
		l.set_cwd(cwd);
		// a group of its own: what it started ends with it
		l.set_child_setup(() => { Posix.setpgid(0, 0); });
		try {
			this.proc = l.spawnv(argv);
		} catch (Error e) {
			this.set_text(e.message);
			return;
		}
		this.cancel = new Cancellable();
		var p = this.proc;
		this.timeout_id = Timeout.add(5000, () => {
			this.timeout_id = 0;
			end_group(p);
			return false;
		});
		this.collect.begin(p.get_stdout_pipe(), this.cancel);
	}

	private static void end_group(Subprocess p) {
		unowned string? id = p.get_identifier();
		int pid = id == null ? 0 : int.parse(id);
		if (pid > 1) Posix.kill((Posix.pid_t) (-pid), Posix.Signal.KILL);
		p.force_exit();
	}

	// Leading lines `@@info TEXT' go above the rest, as soon as they are there.
	// Returns where the rest begins, or -1 while that is not known
	private int read_info(string text, bool complete) {
		int at = 0;
		var s = new StringBuilder();
		while (true) {
			string rest = text.substring(at);
			if (!rest.has_prefix("@@info ")) {
				if (!complete && "@@info ".has_prefix(rest)) return -1;
				break;
			}
			int end = rest.index_of_char('\n');
			if (end < 0 && !complete) return -1;
			if (end < 0) end = rest.length;
			if (s.len > 0) s.append_c('\n');
			s.append(printable(rest.substring(7, end - 7)));
			at = int.min(at + end + 1, text.length);
		}
		this.info.label = s.str;
		this.info.visible = s.len > 0;
		return at;
	}

	private void clear_content() {
		if (this.pic != null) this.pic.paintable = null;
		if (this.tv != null) this.tv.buffer.text = "";
	}

	private async void collect(InputStream s, Cancellable c) {
		var buf = new ByteArray();
		bool known = false;
		var p = this.proc;
		try {
			while (buf.len < CAP) {
				var b = yield s.read_bytes_async(65536, Priority.DEFAULT, c);
				if (b.get_size() == 0) break;
				buf.append(b.get_data());
				if (!known && !c.is_cancelled()) {
					uint8[] part = buf.data[0:uint.min(buf.len, 4096)];
					part += 0;
					known = this.read_info(((string) part).make_valid(), false) >= 0;
					// what is shown below is still the item before: not for long
					if (known && this.wait_id == 0) this.wait_id = Timeout.add(150, () => {
						this.wait_id = 0;
						this.clear_content();
						return false;
					});
				}
			}
		} catch (Error e) {
			return;
		}
		if (c.is_cancelled()) return;
		end_group(p);
		uint8[] z = { 0 };
		buf.append(z);
		string text = ((string) buf.data).make_valid();
		text = text.substring(this.read_info(text, true));
		int end = text.index_of_char('\n');
		if (this.wait_id != 0) Source.remove(this.wait_id);
		this.wait_id = 0;
		if (text.has_prefix("@@image ")) this.set_image(text.substring(8, (end < 0 ? text.length : end) - 8));
		else this.set_text(text);
	}

	private void set_text(string s) {
		if (this.tv == null) {
			this.tv = new Gtk.TextView();
			this.tv.editable = false;
			this.tv.cursor_visible = false;
			this.tv.monospace = true;
			this.tv.add_css_class("textview");
		}
		this.sw.child = this.tv;
		this.tv.buffer.text = "";
		ansi_append(this.tv.buffer, s);
	}

	private ImageJob? image = null;   // still being decoded

	private void set_image(string path) {
		if (this.pic == null) {
			this.pic = new Gtk.Picture();
			this.pic.can_shrink = true;
			this.pic.content_fit = Gtk.ContentFit.CONTAIN;
		}
		this.pic.paintable = null;
		this.image = Images.load(path, (pb) => {
			this.pic.paintable = pb == null ? null : texture_from_pixbuf(pb);
		});
		this.sw.child = this.pic;
	}

	public void scroll(int d) {
		var a = this.sw.vadjustment;
		a.value += d * a.page_size / 2;
	}

	private void stop_proc() {
		if (this.image != null) this.image.cancel.cancel();
		this.image = null;
		if (this.cancel != null) this.cancel.cancel();
		if (this.proc != null) end_group(this.proc);
		if (this.wait_id != 0) Source.remove(this.wait_id);
		this.wait_id = 0;
		if (this.timeout_id != 0) Source.remove(this.timeout_id);
		this.timeout_id = 0;
		this.proc = null;
	}

	public void stop() {
		this.stop_proc();
		if (this.term != null) this.term.shutdown();
		this.term = null;
	}
}

// a line of a dialog's list
class Choice : Gtk.ListBoxRow {
	public string value;
	public int order;
	public int score = 0;

	public Choice(string value, int order, Gtk.Widget child) {
		this.value = value;
		this.order = order;
		this.child = child;
	}
}

// `:: ask': a question over the view
//   kind=confirm|input|choice|pick|log  text=  title=  ok=  cancel=
//   buttons="A|B|C" (answered b1, b2..)  danger=on  mono=on  wide=on
//   value=  select=stem (input)  free=on (pick)  file=PATH (log)
class Dialog : Gtk.Box {
	private unowned View view;
	public string id;
	private string kind;
	private Gtk.Entry? entry = null;
	private Gtk.ListBox? choices = null;
	private Choice? tinted = null;   // the one tinted as selected
	private bool typed_first = false;   // free=typed: a choice only by its whole name
	private Gtk.Button? ok_b = null;
	private Gtk.Button? cancel_b = null;
	private Gtk.Button[] extra = {};
	private bool free = false;
	private string[] keys = {};   // each answers like a button
	private bool stem = false;
	private Gtk.TextView? log = null;
	private string log_file = "";
	private long log_pos = 0;
	private uint log_id = 0;
	private Gtk.ScrolledWindow? body = null;   // text that may be longer than the window
	public delegate void Done(bool ok);
	public Done? on_done = null;

	private static bool on(Cmd c, string k) { return c.get(k) == "on" || c.get(k) == "true"; }

	public Dialog(View view, Cmd c, GenericArray<string>? block = null) {
		Object(orientation: Gtk.Orientation.VERTICAL, spacing: 12);
		this.view = view;
		this.id = c.arg(0, "ask");
		this.kind = c.get("kind", "confirm");
		foreach (var k in c.get("keys").split(" ")) if (k != "") this.keys += k;
		this.halign = Gtk.Align.CENTER;
		this.valign = Gtk.Align.CENTER;
		this.add_css_class("dialog");
		bool wide = on(c, "wide") || this.kind == "log";
		if (wide) this.width_request = int.min(560, int.max(240, view.get_width() - 60));
		if (c.get("title") != "") {
			var t = label(printable(c.get("title")), "title");
			t.wrap = true;
			t.max_width_chars = 46;
			this.append(t);
		}
		if (c.get("text") != "") {
			// `\n' written out in the text is a new line
			var parts = c.get("text").split("\\n");
			var text = new StringBuilder();
			for (int i = 0; i < parts.length; i++) text.append(i > 0 ? "\n" : "").append(printable(parts[i]));
			var l = label(text.str);
			l.wrap = true;
			l.wrap_mode = Pango.WrapMode.WORD_CHAR;
			l.max_width_chars = wide ? 72 : 46;
			if (on(c, "mono")) l.add_css_class("monospace");
			this.body = this.scrolled(l, view.get_height() - 180);
			this.append(this.body);
		}
		if (this.kind == "input") {
			this.entry = new Gtk.Entry();
			this.entry.text = c.get("value");
			this.entry.width_chars = 32;
			this.stem = c.get("select") == "stem";
			this.append(this.entry);
		} else if (this.kind == "choice" || this.kind == "pick") {
			this.make_choices(c, block);
		} else if (this.kind == "log") {
			this.make_log(c);
		}
		var row = hbox(8);
		row.halign = Gtk.Align.END;
		row.homogeneous = false;
		if (c.get("cancel", "Cancel") != "" && this.kind != "log") {
			this.cancel_b = new Gtk.Button.with_label(c.get("cancel", "Cancel"));
			this.cancel_b.set_cursor_from_name("pointer");
			this.cancel_b.clicked.connect(() => this.done(false));
			row.append(this.cancel_b);
		}
		if (c.get("buttons") != "") {
			int n = 0;
			foreach (var name in c.get("buttons").split("|")) {
				if (n >= 4) break;
				var b = new Gtk.Button.with_label(name);
				int which = ++n;
				b.clicked.connect(() => this.view.answered(this.id, true, null, "b%d".printf(which)));
				this.extra += b;
				row.append(b);
			}
		} else if (this.kind != "pick" || this.free) {
			this.ok_b = new Gtk.Button.with_label(c.get("ok", this.kind == "log" ? "Close" : "OK"));
			this.ok_b.add_css_class("suggested-action");
			this.ok_b.set_cursor_from_name("pointer");
			this.ok_b.clicked.connect(() => this.done(true));
			row.append(this.ok_b);
		}
		if (on(c, "danger")) {
			var d = this.ok_b ?? (this.extra.length > 0 ? this.extra[this.extra.length - 1] : null);
			if (d != null) {
				d.remove_css_class("suggested-action");
				d.add_css_class("destructive");
			}
		}
		this.append(row);
	}

	private Gtk.ScrolledWindow scrolled(Gtk.Widget w, int max) {
		var sw = new Gtk.ScrolledWindow();
		sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
		sw.propagate_natural_height = true;
		sw.propagate_natural_width = true;
		sw.max_content_height = int.max(80, max);
		sw.child = w;
		return sw;
	}

	// a list to choose from: the lines of the block, else the items
	private void make_choices(Cmd c, GenericArray<string>? block) {
		this.choices = new Gtk.ListBox();
		string[] texts = {}, values = {};
		if (block != null) {
			foreach (unowned string l in block.data) {
				if (l == "" || texts.length >= 4096) continue;
				texts += l;
				values += l;
			}
		} else {
			foreach (unowned Item it in this.view.items.data) {
				texts += it.text;
				values += this.view.value_of(it);
			}
		}
		// what is under the pointer is what is chosen, unless what is typed counts too
		bool one = !on(c, "free") && c.get("free") != "typed";
		for (int i = 0; i < texts.length; i++) {
			var l = label(printable(texts[i]));
			l.ellipsize = Pango.EllipsizeMode.MIDDLE;
			var row = new Choice(values[i], i, l);
			unowned Choice at = row;
			if (one) Tips.on_move(row, () => this.choices.select_row(at));
			this.choices.append(row);
		}
		if (one) this.choices.add_css_class("single");
		this.choices.row_activated.connect(() => this.done(true));
		if (this.kind == "pick") {
			this.typed_first = c.get("free") == "typed";
			this.free = this.typed_first || on(c, "free");
			this.width_request = int.min(c.get("wide") != "" ? 520 : 360, int.max(240, this.view.get_width() - 60));
			this.entry = new Gtk.Entry();
			this.entry.placeholder_text = this.free ? "Type or choose" : "Search";
			this.choices.set_filter_func((row) => ((Choice) row).score >= 0);
			// the best match first
			this.choices.set_sort_func((a, b) => {
				var x = (Choice) a;
				var y = (Choice) b;
				return x.score != y.score ? (x.score < y.score ? 1 : -1) : x.order - y.order;
			});
			this.entry.changed.connect(this.match_choices);
			this.choices.row_selected.connect((row) => {
				if (this.tinted != null) this.tint_choice(this.tinted);
				this.tinted = row as Choice;
				if (this.tinted != null) this.tint_choice(this.tinted);
			});
			this.append(this.entry);
		}
		this.choices.select_row(this.choices.get_row_at_index(0));
		this.append(this.scrolled(this.choices, int.min(320, this.view.get_height() - 190)));
	}

	private void match_choices() {
		string q = this.entry.text;
		bool smart = q.down() != q;
		Choice? c, own = null;
		for (int i = 0; (c = this.choices.get_row_at_index(i) as Choice) != null; i++) {
			c.score = Match.score(c.value, q, "fuzzy", smart);
			if (c.score >= 0) this.tint_choice(c);
			if (own == null && c.value.casefold() == q.casefold()) own = c;
		}
		this.choices.invalidate_sort();
		this.choices.invalidate_filter();
		// with free=typed what is typed counts, unless it is all of a choice
		c = this.choices.get_row_at_index(0) as Choice;
		if (this.typed_first && q != "") c = own;
		this.choices.select_row(c != null && c.score >= 0 ? c : null);
		var sw = this.choices.get_ancestor(typeof(Gtk.ScrolledWindow)) as Gtk.ScrolledWindow;
		if (sw != null) sw.vadjustment.value = 0;
	}

	private void tint_choice(Choice c) {
		string q = this.entry.text;
		var t = Theme.now();
		var l = (Gtk.Label) c.child;
		if (q == "" && l.attributes == null) return;
		tint_spans(l, Match.spans(l.get_text(), q, "fuzzy", q.down() != q), c.is_selected() ? t.picked_fg : t.fg);
	}

	private void step(int d) {
		var now = this.choices.get_selected_row();
		var row = this.choices.get_row_at_index(now == null ? 0 : now.get_index() + d) as Choice;
		// (those that do not match are all at the end)
		if (row == null || row.score < 0) return;
		this.choices.select_row(row);
		// keep it in sight without taking the keyboard from the entry
		var sw = this.choices.get_ancestor(typeof(Gtk.ScrolledWindow)) as Gtk.ScrolledWindow;
		Graphene.Rect r = {};
		if (sw != null && row.compute_bounds(this.choices, out r))
			sw.vadjustment.clamp_page(r.origin.y, r.origin.y + r.size.height);
	}

	// the output of a command, as it is written
	private void make_log(Cmd c) {
		this.log = new Gtk.TextView();
		this.log.editable = false;
		this.log.cursor_visible = false;
		this.log.monospace = true;
		this.log.wrap_mode = Gtk.WrapMode.WORD_CHAR;
		this.log.add_css_class("textview");
		var sw = new Gtk.ScrolledWindow();
		sw.child = this.log;
		this.body = sw;
		sw.height_request = int.min(260, int.max(100, this.view.get_height() - 140));
		this.append(sw);
		if (!this.view.screen.host.can_run()) return;
		this.log_file = c.get("file");
		this.log_pos = long.parse(c.get("offset", "0"));
		this.read_log();
		this.log_id = Timeout.add(200, () => {
			this.read_log();
			return true;
		});
	}

	private void read_log() {
		if (!regular_file(this.log_file)) return;
		var f = FileStream.open(this.log_file, "r");
		if (f == null || f.seek(0, FileSeek.END) != 0) return;
		long size = f.tell();
		if (size - this.log_pos > 256 * 1024) this.log_pos = size - 256 * 1024;
		if (this.log_pos < 0 || size <= this.log_pos) return;
		f.seek(this.log_pos, FileSeek.SET);
		var buf = new uint8[size - this.log_pos + 1];
		size_t n = f.read(buf[0:size - this.log_pos]);
		this.log_pos += (long) n;
		buf[n] = 0;
		ansi_append(this.log.buffer, ((string) buf).make_valid());
		Gtk.TextIter end;
		this.log.buffer.get_end_iter(out end);
		this.log.scroll_to_iter(end, 0, false, 0, 1);
	}

	public void stop() {
		if (this.log_id != 0) Source.remove(this.log_id);
		this.log_id = 0;
	}

	private void done(bool ok) {
		if (this.on_done != null) {
			this.on_done(ok);
			return;
		}
		string? text = null;
		if (this.kind == "input") text = this.entry.text;
		if (this.choices != null) {
			var r = this.choices.get_selected_row();
			if (this.kind == "pick" && this.free) {
				// a path or what matches nothing is taken as typed
				string t = this.entry.text;
				if (r == null || t.has_prefix("/") || t.has_prefix("~")) text = t;
				else text = ((Choice) r).value;
			} else if (r != null) {
				text = ((Choice) r).value;
			} else if (ok && this.kind == "pick") {
				return;
			}
		}
		this.view.answered(this.id, ok, text);
	}

	public void focus_it() {
		if (this.entry != null) {
			this.entry.grab_focus();
			// the name without its extension, ready to be typed over
			if (this.stem) {
				int dot = this.entry.text.last_index_of_char('.');
				if (dot > 0) this.entry.select_region(0, this.entry.text.substring(0, dot).char_count());
			}
		} else if (this.choices != null) this.choices.get_selected_row()?.grab_focus();
		else if (this.ok_b != null) this.ok_b.grab_focus();
		else if (this.extra.length > 0) this.extra[0].grab_focus();
	}

	// long text is read with the keys that move in a list
	private bool scroll_body(string key) {
		if (this.body == null) return false;
		var a = this.body.vadjustment;
		double last = a.upper - a.page_size, to = a.value;
		if (last <= a.lower) return false;
		switch (key) {
		case "up": case "ctrl-p": to -= 40; break;
		case "down": case "ctrl-n": to += 40; break;
		case "page-up": to -= a.page_size * 0.9; break;
		case "page-down": to += a.page_size * 0.9; break;
		case "home": case "end":
			// in a line being typed they are its own
			if (this.entry != null) return false;
			to = key == "home" ? a.lower : last;
			break;
		default: return false;
		}
		a.value = to.clamp(a.lower, last);
		return true;
	}

	public bool key(string key) {
		if (key in this.keys) {
			var r = this.choices == null ? null : this.choices.get_selected_row();
			this.view.answered(this.id, true, r != null ? ((Choice) r).value :
				this.entry != null ? this.entry.text : null, key);
			return true;
		}
		if (key == "esc" || key == "ctrl-c") {
			this.done(false);
			return true;
		}
		if (this.kind == "pick" && (key == "up" || key == "down" || key == "ctrl-p" || key == "ctrl-n")) {
			this.step(key == "up" || key == "ctrl-p" ? -1 : 1);
			return true;
		}
		if (this.choices == null && this.scroll_body(key)) return true;
		if (key == "enter") {
			var f = this.get_root() == null ? null : this.get_root().get_focus();
			for (int i = 0; i < this.extra.length; i++) {
				if (f == this.extra[i]) {
					this.view.answered(this.id, true, null, "b%d".printf(i + 1));
					return true;
				}
			}
			if (this.extra.length > 0) {
				if (f == this.cancel_b) this.done(false);
				return true;
			}
			this.done(f != this.cancel_b || this.cancel_b == null);
			return true;
		}
		return false;
	}
}
