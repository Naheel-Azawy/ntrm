// The views of one window or inline element, fed by protocol lines.

// What holds a screen
interface Host : Object {
	public abstract void send_event(Event e);
	public abstract void emptied();            // the last view closed
	public abstract void dismissed();          // closed by the user
	public abstract void window_cmd(Cmd c);
	public abstract void host_close();         // `:: close'
	public abstract bool can_run();
	public abstract bool can_clip();
	public abstract int depth();
	public abstract void content_shown();
}

// Stands in for a host that is gone
class Nobody : Object, Host {
	public void send_event(Event e) {}
	public void emptied() {}
	public void dismissed() {}
	public void window_cmd(Cmd c) {}
	public void host_close() {}
	public bool can_run() { return false; }
	public bool can_clip() { return false; }
	public int depth() { return Limit.DEPTH; }
	public void content_shown() {}
}

class Stage : Gtk.Box {
	public unowned Host host;
	private Host nobody = new Nobody();

	// The host goes. An answer still on its way (the clipboard's, a file
	// monitor's) keeps this object, and must find something to talk to
	public void orphan() {
		this.host = this.nobody;
	}

	private Parser parser;
	private Lines sink;
	private HashTable<string, View> views = new HashTable<string, View>(str_hash, str_equal);
	private HashTable<string, View> pending = new HashTable<string, View>(str_hash, str_equal);
	private View? target = null;
	private GenericArray<View> visible_views = new GenericArray<View>();
	private Gtk.Widget? top = null;
	public HashTable<string, string> binds = new HashTable<string, string>(str_hash, str_equal);
	public HashTable<string, GenericArray<string>> menus = new HashTable<string, GenericArray<string>>(str_hash, str_equal);
	public IconLoader icons = new IconLoader();
	public Config config;
	public bool ansi_default = true;
	public bool windows_listed = false;
	private HashTable<string, FileMonitor> watches = new HashTable<string, FileMonitor>(str_hash, str_equal);

	public Stage(Host host, Config config) {
		Object(orientation: Gtk.Orientation.VERTICAL);
		this.host = host;
		this.config = config;
		this.icons.files = host.can_run();
		this.hexpand = true;
		this.vexpand = true;
		this.add_css_class("screen");
		this.sink = new Lines(this);
		this.parser = new Parser(this.sink);
		config.binds.foreach((k, v) => { this.binds[k] = v; });
	}

	public void feed(string line) {
		this.parser.feed(line);
	}

	public void emit_event(Event e) {
		// `:: source windows': accepting one brings it up
		if (this.windows_listed && e.name == "accept" && e.values.length > 0) {
			X11.activate(e.values[0]);
#if WAYLAND
			if (!X11.is_x11()) Wl.activate(int.parse(e.values[0]));
#endif
		}
		this.host.send_event(e);
	}

	public void report_error(string msg) {
		this.host.send_event(new Event("error").key("line", this.parser.lineno.to_string()).value(msg));
	}

	public View? shown_view() {
		var w = this.get_root() == null ? null : this.get_root().get_focus();
		for (; w != null; w = w.get_parent()) if (w is View && this.visible_views.find((View) w)) return (View) w;
		return this.visible_views.length > 0 ? this.visible_views[0] : null;
	}


	// the view lines go to; the first item makes `main'
	private View cur() {
		if (this.target == null || this.target.closed) {
			var v = this.views["main"];
			if (v == null) {
				v = new View(this, "main");
				this.views["main"] = v;
				this.place(v, "", 0);
			}
			this.target = v;
		}
		return this.target;
	}

	// left and right between views side by side
	public bool focus_neighbour(View from, bool right) {
		var s = from.get_parent() as Split;
		if (s == null) return false;
		if (s.folded) {
			// the pane out of sight comes and goes with the arrows
			if (right == (from == (Gtk.Widget) s.second)) return false;
			s.set_open(right);
			return true;
		}
		var other = (s.first == (Gtk.Widget) from ? s.second : s.first) as View;
		bool other_after = (s.first == (Gtk.Widget) from) != s.second_first;
		if (other == null || other_after != right) return false;
		other.focus_view();
		return true;
	}

	// is the window too narrow for its second pane
	public bool folded = false;

	private void set_folded(bool on) {
		this.folded = on;
		foreach (unowned View v in this.views.get_values()) v.tools_changed();
		foreach (unowned View v in this.pending.get_values()) v.tools_changed();
	}

	// the folded pane, brought out or put away; false if there is none
	public bool toggle_drawer() {
		var s = this.top as Split;
		if (s == null || !s.folded) return false;
		s.set_open(!s.open);
		return true;
	}

	public bool close_drawer() {
		var s = this.top as Split;
		if (s == null || !s.open) return false;
		s.set_open(false);
		return true;
	}

	public void type_in(string name, string text) {
		this.close_drawer();
		var v = this.views[name];
		if (v == null) return;
		// another view stands in its place: typing brings it back
		if (!this.visible_views.find(v)) {
			foreach (unowned View o in this.visible_views.data) {
				if (o.get_str("back") == name) {
					this.switch_view(o, name);
					break;
				}
			}
		}
		v.type(text);
	}

	// `show=VIEW' on an item, `back=VIEW' on a view: VIEW takes the place
	// of `from', which stays as it is and can come back
	public void switch_view(View from, string name) {
		uint i;
		if (!this.visible_views.find(from, out i)) return;
		var to = this.views[name];
		if (to == null) {
			to = this.pending.take(name);
			if (to == null) return;
			this.views[name] = to;
		}
		if (to == from || this.visible_views.find(to)) return;
		this.replace_widget(from, to);
		this.visible_views[(int) i] = to;
		to.refresh();
		Idle.add(() => {
			if (!to.closed) to.focus_view();
			return false;
		});
	}

	private void set_root(Gtk.Widget? w) {
		if (this.top == w) return;
		if (this.top != null) this.remove(this.top);
		this.top = w;
		if (w != null) this.append(w);
	}

	// puts a view on screen: alone, over an old one of its name, or beside
	private void place(View v, string at, int size, int narrow_below = 0, bool drawer = false) {
		for (int i = 0; i < this.visible_views.length; i++) {
			var old = this.visible_views[i];
			if (old == v) return;
			if (old.view_name == v.view_name && at == "") {
				this.replace_widget(old, v);
				this.visible_views[i] = v;
				old.destroy_view();
				return;
			}
		}
		if (at == "" || this.top == null) {
			foreach (unowned View o in this.visible_views.data) this.detach(o);
			this.visible_views.length = 0;
			this.set_root(v);
		} else {
			double share = size.clamp(5, 95) / 100.0;
			var old_root = this.top;
			this.remove(old_root);
			this.top = null;
			var split = new Split(old_root, v, at == "up" || at == "down", share, at == "left" || at == "up");
			split.narrow_below = narrow_below;
			if (drawer && at == "right" && narrow_below > 0) {
				split.make_drawer();
				split.fold_changed.connect(() => this.set_folded(split.folded));
			}
			this.set_root(split);
		}
		this.visible_views.add(v);
	}

	private void replace_widget(Gtk.Widget old, Gtk.Widget w) {
		var p = old.get_parent();
		if (p == this) this.set_root(w);
		else if (p is Split) ((Split) p).swap(old, w);
	}

	// takes a view out of its split: the other side takes the split's place
	private void detach(View v) {
		var p = v.get_parent();
		if (p == this) {
			this.set_root(null);
		} else if (p is Split) {
			var s = (Split) p;
			var other = s.dissolve(v);
			this.replace_widget(s, other);
		}
	}

	private void hide_view(View v) {
		if (!this.visible_views.remove(v)) return;
		this.detach(v);
	}

	public void close_view(View v) {
		if (v.closed) return;
		this.hide_view(v);
		v.destroy_view();
		if (this.views[v.view_name] == v) this.views.remove(v.view_name);
		if (this.target == v) this.target = null;
		if (this.visible_views.length == 0) this.host.emptied();
		else this.visible_views[0].focus_view();
	}

	// Close what has shown its end: what is around it is not to be seen without it
	public void left(View v) {
		if (this.visible_views.length == 1 && this.visible_views[0] == v) this.host.host_close();
		else this.close_view(v);
	}

	public void close_all() {
		foreach (unowned View v in this.visible_views.data) {
			this.detach(v);
		}
		this.views.foreach((k, v) => v.destroy_view());
		this.pending.foreach((k, v) => v.destroy_view());
		this.views.remove_all();
		this.pending.remove_all();
		this.visible_views.length = 0;
		this.set_root(null);
		this.target = null;
		this.watches.foreach((k, m) => m.cancel());
		this.watches.remove_all();
	}

	// Esc, a click elsewhere or closing the window
	public void abort(View? v = null) {
		var view = v ?? this.shown_view();
		if (view == null) {
			this.host.dismissed();
			return;
		}
		if (view.leaving) return;
		bool stay = view.stays();
		this.emit_event(new Event("abort").key("view", view.view_name));
		if (view.get_str("closes") == "window") {
			this.host.dismissed();
			return;
		}
		if (stay) this.emit_event(new Event("closed"));
		if (!stay && view.leave(null)) return;
		this.close_view(view);
		if (stay) this.host.dismissed();
	}

	public void content_changed() {
		if (this.visible_views.length > 0) this.host.content_shown();
	}

	public void command(Cmd c, GenericArray<string>? block) {
		switch (c.name) {
		case "item":
			this.add_item(c);
			break;
		case "group": {
			var g = new Group();
			g.name = c.arg(0);
			g.text = c.get("text");
			g.cursor = c.get("cursor");
			if (!Lex.valid_id(g.name) || !Mosaic.pair(c.get("size"), "x", 1, out g.width, out g.height)) {
				this.report_error("a group needs a name and a size");
				break;
			}
			if (c.has("pos") && !(g.placed = Mosaic.pair(c.get("pos"), ",", -Mosaic.MOST, out g.x, out g.y))) this.report_error("bad pos");
			g.open = g.placed && c.get("open") == "on";
			this.cur().add_group(g);
			break;
		}
		case "items":
			if (!c.has("list")) break;
			if (block == null) this.cur().begin_list();
			else {
				this.cur().apply_with(c);
				this.cur().end_list(c.get("list"));
			}
			break;
		case "del":
			this.cur().delete_ids(c);
			break;
		case "clear":
			this.cur().clear();
			break;
		case "source":
			// reading files and the desktop needs a trusted source
			if (!this.host.can_run()) this.report_error("a source needs a trusted source");
			else if (c.arg(0) != "") this.cur().set_source(c);
			break;
		case "set":
			this.cur().apply_set(c);
			break;
		case "view": {
			string n = c.arg(0);
			if (!Lex.valid_id(n)) { this.report_error("bad view name"); break; }
			if (this.views.size() + this.pending.size() >= Limit.VIEWS) { this.report_error("too many views"); break; }
			if (this.pending[n] != null) this.pending[n].destroy_view();
			var v = new View(this, n);
			this.pending[n] = v;
			this.target = v;
			if (c.kv.size() > 0) v.apply_set(c);
			break;
		}
		case "show": {
			string n = c.arg(0);
			var v = this.pending.take(n) ?? this.views[n];
			if (v == null) { this.report_error("no view " + n); break; }
			var old = this.views[n];
			this.views[n] = v;
			string at = c.get("at");
			int size = int.parse(c.get("size", "50"));
			int narrow_below = int.parse(c.get("narrow-below", "0"));
			bool drawer = c.get("narrow") == "drawer";
			if (old != null && old != v) {
				if (this.visible_views.find(old) && at == "") this.place(v, "", 0);
				else {
					this.hide_view(old);
					old.destroy_view();
					this.place(v, at, size, narrow_below, drawer);
				}
			} else {
				this.place(v, at, size, narrow_below, drawer);
			}
			v.refresh();
			if (at == "") v.focus_view();
			// a split moves the views about: the keyboard stays with the first
			else if (this.visible_views.length > 0) {
				var first = this.visible_views[0];
				Idle.add(() => {
					if (!first.closed) first.focus_view();
					return false;
				});
			}
			break;
		}
		case "hide": {
			var v = this.views[c.arg(0)];
			if (v != null) this.hide_view(v);
			if (this.visible_views.length == 0) this.host.emptied();
			break;
		}
		case "tool":
			this.cur().set_tool(c);
			break;
		case "progress":
			this.cur().set_task(c);
			this.content_changed();
			break;
		case "mark":
			if (block != null) this.cur().mark_values(block);
			break;
		case "emit":
			if (Lex.valid_id(c.arg(0))) this.cur().emit_name(c.arg(0));
			break;
		case "bind":
		case "unbind": {
			string key = c.arg(0).down();
			string act = c.name == "unbind" ? "" : c.arg(1) + (c.args.length > 2 ? " " + c.arg(2) : "");
			if (key == "") break;
			if (key == "all" && act == "") {
				if (this.target != null && !this.target.closed) this.target.reset_binds();
				break;
			}
			if (this.target != null && !this.target.closed) this.target.bind_key(key, act);
			else if (act == "") this.binds.remove(key);
			else this.binds[key] = act;
			break;
		}
		case "menu":
			if (block != null && Lex.valid_id(c.arg(0))) this.menus[c.arg(0)] = block;
			break;
		case "popup":
			this.cur().popup(c.arg(0));
			break;
		case "side":
			if (block != null) this.cur().set_side(block);
			break;
		case "ask":
			if (!Lex.valid_id(c.arg(0))) { this.report_error("ask needs an id"); break; }
			this.cur().ask(c, block);
			this.content_changed();
			break;
		case "note":
			this.cur().note(c.arg(0), c.get("kind") == "error", c.get("id"), c.get("action"),
				int.parse(c.get("timeout", "0")));
			this.content_changed();
			break;
		case "clip":
			this.clipboard(c, block);
			break;
		case "watch":
			if (this.host.can_run()) this.watch(c.arg(0));
			break;
		case "unwatch": {
			var m = this.watches.take(c.arg(0));
			if (m != null) m.cancel();
			break;
		}
		case "window":
			foreach (var k in c.kv.get_keys()) if (!(k in WINDOW_KEYS)) this.report_error("unknown window key " + k);
			this.host.window_cmd(c);
			break;
		case "term":
			this.term_cmd(c);
			break;
		case "close":
			this.host.host_close();
			break;
		default:
			this.report_error("unknown command " + c.name);
			break;
		}
	}

	public void item(string text) {
		this.cur().add_text(text);
	}

	private void add_item(Cmd c) {
		var it = new Item();
		it.text = c.arg(0);
		string id = c.get("id");
		if (id != "" && !Lex.valid_id(id)) { this.report_error("bad id"); return; }
		it.id = id;
		if (c.has("value")) it.value = c.get("value");
		it.icon = c.get("icon");
		it.sub = c.get("sub");
		it.tip = c.get("tip");
		it.run = c.get("run");
		it.confirm = c.has("confirm") ? c.get("confirm") : c.args.length > 1 && c.arg(1) == "confirm" ? "on" : "";
		it.at = c.get("at");
		it.menu = c.get("menu");
		it.data = c.get("data");
		it.when = c.get("when");
		it.klass = c.get("class");
		it.ellipsize = c.get("ellipsize") == "on";
		it.spacing = int.parse(c.get("spacing")).clamp(0, 64);
		it.hover = c.get("hover") != "off";
		it.show = c.get("show");
		if (c.has("size") && !Mosaic.pair(c.get("size"), "x", 1, out it.width, out it.height)) this.report_error("bad size");
		if (c.has("pos") && !(it.placed = Mosaic.pair(c.get("pos"), ",", -Mosaic.MOST, out it.x, out it.y))) this.report_error("bad pos");
		it.group = c.get("group");
		it.fg = c.get("fg");
		it.bg = c.get("bg");
		it.marked = c.has("mark") || (c.args.length > 1 && c.arg(1) == "mark");
		this.cur().add_item(it);
	}

	private void term_cmd(Cmd c) {
		if (c.has("run")) this.cur().term_cmd = Lex.argv(c.get("run"));
		if (this.host.can_run()) this.config.apply_term(c);
	}

	private void watch(string path) {
		if (path == "" || this.watches.contains(path) || this.watches.size() >= 256) return;
		try {
			var m = File.new_for_path(path).monitor(FileMonitorFlags.NONE);
			uint soon = 0;
			m.changed.connect((f, o, ev) => {
				if (ev == FileMonitorEvent.CHANGED || soon != 0) return;
				// one event for a burst of changes
				soon = Timeout.add(300, () => {
					soon = 0;
					if (!m.is_cancelled()) this.emit_event(new Event("changed").value(path));
					return false;
				});
			});
			this.watches[path] = m;
		} catch (Error e) {
			this.report_error(e.message);
		}
	}

	private GenericArray<ClipJob> clip_waiting = new GenericArray<ClipJob>();

	private void clipboard(Cmd c, GenericArray<string>? block) {
		if (!this.host.can_clip()) {
			this.report_error("the clipboard needs a trusted source");
			return;
		}
		this.clip_waiting.add(new ClipJob(c, block));
		if (this.clip_waiting.length == 1) this.clip_when_focused(0);
	}

	// Wayland gives the clipboard only to the client that has the keyboard, and
	// a script may ask before its window is up. Waits for that, two seconds at
	// most, so that `clip get' is always answered; the order is kept.
	private void clip_when_focused(int tries) {
		var win = this.get_root() as Gtk.Window;
		if (!X11.is_x11() && tries < 40 && (win == null || !win.is_active)) {
			Timeout.add(50, () => {
				this.clip_when_focused(tries + 1);
				return false;
			});
			return;
		}
		var job = this.clip_waiting[0];
		this.clip_now(job.cmd, job.block);
		this.clip_waiting.remove_index(0);
		// what another program has just set for us takes a moment to be seen here
		if (this.clip_waiting.length > 0) Timeout.add(X11.is_x11() ? 0 : 100, () => {
			this.clip_when_focused(tries);
			return false;
		});
	}

	private void clip_now(Cmd c, GenericArray<string>? block) {
		string op = c.arg(0);
		if (op == "get") {
			Clip.get_files(this, (mode, paths) => {
				if (paths.size > 0) {
					var e = new Event("clip").key("kind", "files").key("mode", mode);
					foreach (var p in paths) e.value(p);
					this.emit_event(e);
				} else {
					this.get_clipboard().read_text_async.begin(null, (o, r) => {
						var e = new Event("clip").key("kind", "text");
						try {
							string? t = this.get_clipboard().read_text_async.end(r);
							if (t != null) foreach (var l in t.split("\n")) e.value(l);
						} catch (Error err) {}
						this.emit_event(e);
					});
				}
			});
		} else if ((op == "copy" || op == "cut") && block != null) {
			if (c.arg(1) == "files") {
				var paths = new Gee.ArrayList<string>();
				foreach (unowned string l in block.data) if (l != "") paths.add(l);
				Clip.set_files_unasked(this, op, paths);
			} else {
				var b = new StringBuilder();
				for (int i = 0; i < block.length; i++) b.append(i > 0 ? "\n" : "").append(block[i]);
				Clip.set_text_unasked(this, b.str);
			}
		}
	}
}


class ClipJob {
	public Cmd cmd;
	public GenericArray<string>? block;
	public ClipJob(Cmd c, GenericArray<string>? b) {
		this.cmd = c;
		this.block = b;
	}
}

// The parser's output goes to the screen
class Lines : Sink {
	private unowned Stage screen;
	public Lines(Stage s) { this.screen = s; }
	public override void item(string text) { this.screen.item(text); }
	public override void command(Cmd c, GenericArray<string>? b) { this.screen.command(c, b); }
	public override void error(string m, int line) { this.screen.report_error(m); }
}
