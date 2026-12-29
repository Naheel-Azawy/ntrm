// The parts a file manager is made of, around the content of a view: header
// tools, path bar, sidebar, menus, running tasks, selection by dragging, and
// the choices remembered between runs.

// a widget tree walked for the rows that are on screen
delegate void RowFunc(RowBox row);

void each_row(Gtk.Widget w, RowFunc f) {
	if (w is RowBox) {
		f((RowBox) w);
		return;
	}
	if (!w.get_child_visible()) return;
	for (var c = w.get_first_child(); c != null; c = c.get_next_sibling()) each_row(c, f);
}

// the row under a point of `w', null on empty space
RowBox? row_at(Gtk.Widget w, double x, double y) {
	for (var at = w.pick(x, y, Gtk.PickFlags.DEFAULT); at != null && at != w; at = at.get_parent()) {
		if (at is RowBox) return (RowBox) at;
		// the padding of a row or cell belongs to it
		var child = at.get_first_child();
		if (child is RowBox) return (RowBox) child;
	}
	return null;
}

IconPic icon_image(View view, string name, int size) {
	var img = new IconPic();
	img.pixel_size = size;
	view.screen.icons.request(img, name, size, true);
	return img;
}

Gtk.Button flat_button(string tip = "") {
	var b = new Gtk.Button();
	b.has_frame = false;
	b.focus_on_click = false;
	b.set_cursor_from_name("pointer");   // one click does it
	if (tip != "") Tips.set(b, printable(tip));
	return b;
}

// ---- header tools ------------------------------------------------------

// `:: tool ID icon=NAME [side=end] [menu=NAME] [do=ACTION] [active=] [enabled=]'
class Tools : Object {
	private unowned View view;
	private GenericArray<string> order = new GenericArray<string>();
	private HashTable<string, HashTable<string, string>> all =
		new HashTable<string, HashTable<string, string>>(str_hash, str_equal);
	public Gtk.Box start = hbox(2);
	public Gtk.Box end = hbox(2);
	public bool dirty = false;

	public Tools(View view) {
		this.view = view;
	}

	public bool empty() { return this.order.length == 0; }

	public void set_cmd(Cmd c) {
		string id = c.arg(0);
		if (!Lex.valid_id(id)) {
			this.view.screen.report_error("tool needs an id");
			return;
		}
		if (c.arg(1) == "remove") {
			if (this.all.remove(id)) {
				uint at;
				if (this.order.find_with_equal_func(id, str_equal, out at)) this.order.remove_index(at);
			}
		} else {
			var t = this.all[id];
			if (t == null) {
				if (this.order.length >= 32) return;
				t = new HashTable<string, string>(str_hash, str_equal);
				this.all[id] = t;
				this.order.add(id);
			}
			c.kv.foreach((k, v) => { t[k] = v; });
		}
		this.dirty = true;
	}

	public void build() {
		if (!this.dirty) return;
		this.dirty = false;
		remove_children(this.start);
		remove_children(this.end);
		foreach (unowned string id in this.order.data) {
			var t = this.all[id];
			// `when=narrow': only while the second pane is folded away
			if (t["when"] == "narrow" && !this.view.screen.folded) continue;
			var b = flat_button(t["tip"] ?? "");
			b.add_css_class("tool");
			if (t["icon"] != null) b.child = icon_image(this.view, t["icon"], 16);
			else b.child = label(printable(t["text"] ?? id));
			b.sensitive = (t["enabled"] ?? "on") != "off" && t["enabled"] != "false";
			if (!b.sensitive) b.cursor = null;
			if (t["active"] == "on" || t["active"] == "true") b.add_css_class("active");
			string name = id;
			b.clicked.connect(() => {
				var now = this.all[name];
				if (now == null) return;
				if (now["menu"] != null) this.view.popup_at(now["menu"], b);
				else if (now["do"] != null) this.view.action(now["do"], "tool");
				else this.view.emit_name(name);
			});
			(t["side"] == "end" ? this.end : this.start).append(b);
		}
	}
}

// ---- path bar ----------------------------------------------------------

// crumbs of `path', under a "Home" crumb when it is inside `home'
class PathBar : Gtk.Box {
	private unowned View view;
	private Gtk.Box box = hbox();
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();

	public PathBar(View view) {
		this.view = view;
		this.sw.hscrollbar_policy = Gtk.PolicyType.EXTERNAL;
		this.sw.vscrollbar_policy = Gtk.PolicyType.NEVER;
		this.sw.hexpand = true;
		this.hexpand = true;
		this.add_css_class("pathbar");
		this.sw.child = this.box;
		this.append(this.sw);
		this.sw.hadjustment.changed.connect(() => this.sw.hadjustment.value = this.sw.hadjustment.upper);
		// the free part of the bar (crumbs take their own clicks)
		var click = new Gtk.GestureClick();
		click.released.connect(() => this.go_to());
		this.add_controller(click);
	}

	private void go_to() {
		this.view.emit(new Event("go").key("view", this.view.view_name).key("from", "bar"));
	}

	public void show_path(string path, string home) {
		remove_children(this.box);
		string[] names = {};
		string[] targets = {};
		string icon = "";
		int bar = path.index_of_char('|');
		if (!path.has_prefix("/") && bar > 0) {
			// `ICON|Label': a place that is not a folder
			icon = path.substring(0, bar);
			names += path.substring(bar + 1);
			targets += path.substring(bar + 1);
		} else {
			string p = path;
			bool in_home = home != "" && (p == home || p.has_prefix(home + "/"));
			while (p != "/" && p != "." && p != "" && !(in_home && p == home)) {
				names += Path.get_basename(p);
				targets += p;
				p = Path.get_dirname(p);
			}
			if (in_home) {
				icon = "user-home-symbolic";
				names += "Home";
				targets += home;
			} else if (path.has_prefix("/")) {
				icon = "drive-harddisk-symbolic";
				names += "";
				targets += "/";
			}
		}
		for (int i = names.length - 1; i >= 0; i--) {
			if (i < names.length - 1) this.box.append(label("/", "crumb-sep"));
			var b = flat_button();
			b.focusable = false;
			var inner = hbox(6);
			if (i == names.length - 1 && icon != "") inner.append(icon_image(this.view, icon, 16));
			if (names[i] != "") inner.append(label(printable(names[i])));
			b.child = inner;
			if (i == 0) b.add_css_class("current");
			string target = targets[i];
			bool here = i == 0;
			b.clicked.connect(() => {
				if (here) this.go_to();
				else this.view.emit(new Event("go").key("view", this.view.view_name).key("from", "path").value(target));
			});
			if (target.has_prefix("/")) drop_on(this.view, b, target);
			this.box.append(b);
		}
	}
}

// is `target' the file itself or the folder it is already in
bool same_place(File f, string target) {
	var t = File.new_for_path(target);
	var up = f.get_parent();
	return f.equal(t) || up != null && up.equal(t);
}

// files dropped on a widget that stands for a place
void drop_on(View view, Gtk.Widget w, string target) {
	Drops.accept(w, view, (x, y) => target);
}

const Gdk.DragAction DROPS = Gdk.DragAction.COPY | Gdk.DragAction.MOVE | Gdk.DragAction.LINK;

// Dropped files, with the rules of Nautilus and Windows Explorer: onto the same
// file system they are moved, onto another one copied. Ctrl copies, Shift
// moves, Alt or Ctrl+Shift links
namespace Drops {
	internal delegate string TargetAt(double x, double y);

	private uint64 device(string path) {
		Posix.Stat st;
		return Posix.stat(path, out st) == 0 ? (uint64) st.st_dev : uint64.MAX;
	}

	private Gdk.DragAction wanted(Gtk.DropTarget dt, Gdk.FileList? list, string target) {
		var drop = dt.current_drop;
		if (drop == null) return Gdk.DragAction.COPY;
		var can = drop.get_actions() & DROPS;
		var kb = drop.device.get_seat() == null ? null : drop.device.get_seat().get_keyboard();
		var mod = kb == null ? 0 : kb.modifier_state;
		bool ctrl = (mod & Gdk.ModifierType.CONTROL_MASK) != 0, shift = (mod & Gdk.ModifierType.SHIFT_MASK) != 0;
		Gdk.DragAction want;
		if (ctrl && shift || (mod & Gdk.ModifierType.ALT_MASK) != 0) want = Gdk.DragAction.LINK;
		else if (ctrl) want = Gdk.DragAction.COPY;
		else if (shift) want = Gdk.DragAction.MOVE;
		// one action left: the source or the compositor has seen the keys
		else if (can == Gdk.DragAction.COPY || can == Gdk.DragAction.MOVE || can == Gdk.DragAction.LINK) return can;
		else {
			want = Gdk.DragAction.MOVE;
			uint64 dev = device(target);
			if (list != null) foreach (var f in list.get_files()) {
				string? p = f.get_path();
				// the file itself, not what a link points to
				string? dir = p == null ? null : Path.get_dirname(p);
				if (dir == null || device(dir) != dev) want = Gdk.DragAction.COPY;
			}
		}
		return want;
	}

	internal void accept(Gtk.Widget w, View view, owned TargetAt target_at) {
		var dt = new Gtk.DropTarget(typeof(Gdk.FileList), DROPS);
		dt.preload = true;   // what is dragged decides what is offered
		dt.motion.connect((x, y) => {
			var v = dt.get_value();
			var a = wanted(dt, v == null ? null : (Gdk.FileList) v.get_boxed(), target_at(x, y));
			var can = dt.current_drop == null ? a : dt.current_drop.get_actions();
			return (a & can) != 0 ? a : can & DROPS;
		});
		dt.drop.connect((val, x, y) => {
			var list = (Gdk.FileList) val.get_boxed();
			string target = target_at(x, y);
			var a = wanted(dt, list, target);
			var e = new Event("drop").key("view", view.view_name).key("target", target)
				.key("action", a == Gdk.DragAction.MOVE ? "move" : a == Gdk.DragAction.LINK ? "link" : "copy");
			int n = 0;
			foreach (var f in list.get_files()) {
				string? p = f.get_path();
				if (p == null || p.index_of_char('\n') >= 0 || same_place(f, target)) continue;
				e.value(p);
				n++;
			}
			if (n == 0) return false;
			view.emit(e);
			return true;
		});
		w.add_controller(dt);
	}
}

// ---- sidebar -----------------------------------------------------------

// `TEXT[\tVALUE[\tICON[\tSECTION[\teject]]]]' per line
class SidePane : Gtk.Box {
	private unowned View view;
	private Gtk.ListBox list = new Gtk.ListBox();
	private string[] values = {};
	private string[] sections = {};

	public SidePane(View view) {
		this.view = view;
		var sw = new Gtk.ScrolledWindow();
		sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
		sw.vexpand = true;
		sw.hexpand = true;
		// set here, or the child's expanding would widen the sidebar
		this.hexpand = false;
		this.width_request = 200;
		this.overflow = Gtk.Overflow.HIDDEN;
		this.add_css_class("side");
		this.list.selection_mode = Gtk.SelectionMode.SINGLE;
		this.list.activate_on_single_click = true;
		this.list.set_cursor_from_name("pointer");
		this.list.row_activated.connect((row) => {
			this.view.close_drawer();
			this.view.emit(new Event("go").key("view", this.view.view_name).key("from", "side")
				.value(this.values[row.get_index()]));
		});
		this.list.set_header_func((row, before) => {
			int i = row.get_index();
			bool first = before != null && this.sections[i] != this.sections[before.get_index()];
			row.set_header(first ? new Gtk.Separator(Gtk.Orientation.HORIZONTAL) : null);
		});
		sw.child = this.list;
		this.append(sw);
	}

	public int lines { get { return this.values.length; } }

	public void set_lines(GenericArray<string> lines, string active) {
		Gtk.Widget? c;
		while ((c = this.list.get_row_at_index(0)) != null) this.list.remove(c);
		this.values = {};
		this.sections = {};
		foreach (unowned string l in lines.data) {
			if (this.values.length >= 512) break;
			var p = l.split("\t");
			if (p.length == 0) continue;
			string value = p.length > 1 && p[1] != "" ? p[1] : p[0];
			this.values += value;
			this.sections += p.length > 3 ? p[3] : "";
			var row = hbox(10);
			row.add_css_class("side-entry");
			if (p.length > 2 && p[2] != "") row.append(icon_image(this.view, p[2], 16));
			var name = label(printable(p[0]));
			name.ellipsize = Pango.EllipsizeMode.END;
			name.hexpand = true;
			row.append(name);
			if (p.length > 4 && p[4] == "eject") {
				var b = flat_button("Unmount");
				b.add_css_class("eject");
				b.child = icon_image(this.view, "media-eject-symbolic", 14);
				b.clicked.connect(() => this.view.emit(new Event("go").key("view", this.view.view_name)
					.key("from", "eject").value(value)));
				row.append(b);
			}
			var lr = new Gtk.ListBoxRow();
			lr.child = row;
			lr.focusable = false;
			if (value.has_prefix("/")) drop_on(this.view, lr, value);
			this.list.append(lr);
		}
		this.set_active(active);
	}

	public void set_active(string value) {
		this.list.unselect_all();
		for (int i = 0; i < this.values.length; i++) {
			if (this.values[i] == value) this.list.select_row(this.list.get_row_at_index(i));
		}
	}
}

// ---- menus -------------------------------------------------------------

// A line of `:: menu': `LABEL', `-', or `ID\tLABEL[\tkey=.. do=.. when=..
// checked=on]'. `when' is a list: one, many, file, dir, ext:a;b
class MenuEntry {
	public string id = "";
	public string label = "";
	public string key = "";
	public string act = "";
	public string when = "";
	public string run = "";
	public string confirm = "";
	public string icon = "";
	public bool checked = false;
	public bool separator = false;
	public bool quiet = false;   // `danger=off': asks first, but is not red

	public MenuEntry(string line) {
		if (line == "-" || line == "") {
			this.separator = true;
			return;
		}
		var p = line.split("\t", 3);
		this.id = p[0];
		this.label = p.length > 1 ? p[1] : p[0];
		if (p.length < 3) return;
		string err;
		var words = Lex.split(p[2], out err);
		if (words == null) return;
		for (int i = 0; i < words.length; i++) {
			var w = words[i];
			if (w.key == "key") this.key = w.val;
			else if (w.key == "do") this.act = w.val;
			else if (w.key == "when") this.when = w.val;
			else if (w.key == "run") this.run = w.val;
			else if (w.key == "confirm") this.confirm = w.val;
			else if (w.key == "danger") this.quiet = w.val == "off";
			else if (w.key == "icon") this.icon = w.val;
			else if (w.key == "checked") this.checked = w.val == "on" || w.val == "true";
		}
	}

	public bool applies(int count, bool any_dir, string name) {
		if (this.when == "") return true;
		foreach (var cond in this.when.split(",")) {
			if (cond == "one" && count != 1) return false;
			if (cond == "many" && count < 2) return false;
			if (cond == "file" && any_dir) return false;
			if (cond == "dir" && !any_dir) return false;
			if (cond.has_prefix("ext:")) {
				bool hit = false;
				foreach (var x in cond.substring(4).split(";")) if (name.down().has_suffix("." + x)) hit = true;
				if (!hit) return false;
			}
		}
		return true;
	}
}

// ---- running tasks -----------------------------------------------------

// `:: progress ID text=.. [detail=..] value=0..1|-1 [cancel=on]', `ID done'
class Tasks : Gtk.Box {
	private unowned View view;
	private HashTable<string, Task> all = new HashTable<string, Task>(str_hash, str_equal);
	private uint pulse_id = 0;

	private class Task {
		public Gtk.Box box = vbox(2);
		public Gtk.Label text = label("");
		public Gtk.Label detail = label("", "sub");
		public Gtk.ProgressBar bar = new Gtk.ProgressBar();
		public Gtk.Button cancel;
		public bool pulsing = false;
	}

	public Tasks(View view) {
		Object(orientation: Gtk.Orientation.VERTICAL);
		this.view = view;
		this.add_css_class("tasks");
		this.visible = false;
	}

	public void set_cmd(Cmd c) {
		string id = c.arg(0);
		if (!Lex.valid_id(id)) return;
		var t = this.all[id];
		if (c.arg(1) == "done") {
			if (t != null) this.remove(t.box);
			this.all.remove(id);
			this.visible = this.all.size() > 0;
			return;
		}
		if (t == null) {
			if (this.all.size() >= 32) return;
			t = new Task();
			t.cancel = flat_button("Cancel");
			t.cancel.child = icon_image(this.view, "process-stop-symbolic", 16);
			t.cancel.visible = false;
			string name = id;
			t.cancel.clicked.connect(() => this.view.emit(new Event("cancel").key("id", name)));
			var head = hbox(8);
			t.text.hexpand = true;
			t.text.ellipsize = Pango.EllipsizeMode.MIDDLE;
			t.detail.ellipsize = Pango.EllipsizeMode.MIDDLE;
			head.append(t.text);
			head.append(t.cancel);
			t.box.add_css_class("task");
			t.box.append(head);
			t.box.append(t.bar);
			t.box.append(t.detail);
			this.all[id] = t;
			this.append(t.box);
			this.visible = true;
		}
		if (c.has("text")) t.text.label = printable(c.get("text"));
		if (c.has("detail")) t.detail.label = printable(c.get("detail"));
		t.detail.visible = t.detail.label != "";
		if (c.has("cancel")) t.cancel.visible = c.get("cancel") == "on" || c.get("cancel") == "true";
		if (c.has("value")) {
			double v = double.parse(c.get("value"));
			t.pulsing = v < 0;
			if (v >= 0) t.bar.fraction = v.clamp(0, 1);
			else t.bar.pulse();
		}
		this.pulse();
	}

	private void pulse() {
		if (this.pulse_id != 0) return;
		this.pulse_id = Timeout.add(150, () => {
			bool any = false;
			this.all.foreach((k, t) => {
				if (t.pulsing) {
					t.bar.pulse();
					any = true;
				}
			});
			if (!any) this.pulse_id = 0;
			return any;
		});
	}

	public void stop() {
		if (this.pulse_id != 0) Source.remove(this.pulse_id);
		this.pulse_id = 0;
	}
}

// ---- selection by dragging ---------------------------------------------

// A rectangle drawn from empty space marks the rows it touches
class Rubber : Object {
	private unowned View view;
	private Gtk.Box rect = vbox();
	private bool active = false;
	private bool on_row = false;
	private double x0;
	private double y0;

	public Rubber(View view, Gtk.Overlay over, Gtk.Widget area) {
		this.view = view;
		this.rect.add_css_class("rubber");
		this.rect.halign = Gtk.Align.START;
		this.rect.valign = Gtk.Align.START;
		this.rect.can_target = false;
		this.rect.visible = false;
		over.add_overlay(this.rect);

		var drag = new Gtk.GestureDrag();
		drag.drag_begin.connect((x, y) => {
			this.active = false;
			if (!view.get_on("multi")) return;
			var on = row_at(area, x, y);
			Graphene.Point rp = {}, rq = { (float) x, (float) y };
			if (on != null && (!view.is_files() || area.compute_point(on, rq, out rp) && on.grips(on, rp.x, rp.y))) return;
			this.on_row = on != null;
			// the scrollbar is not empty space
			var at = area.pick(x, y, Gtk.PickFlags.DEFAULT);
			for (; at != null && at != area; at = at.get_parent()) if (at is Gtk.Scrollbar || at is Gtk.Button) return;
			Graphene.Point p = {}, q = { (float) x, (float) y };
			if (!area.compute_point(over, q, out p)) return;
			this.x0 = p.x;
			this.y0 = p.y;
			this.active = true;
		});
		drag.drag_update.connect((dx, dy) => {
			if (!this.active || (dx.abs() < 4 && dy.abs() < 4)) return;
			drag.set_state(Gtk.EventSequenceState.CLAIMED);
			int x = (int) double.min(this.x0, this.x0 + dx), y = (int) double.min(this.y0, this.y0 + dy);
			int w = (int) dx.abs(), h = (int) dy.abs();
			x = x.clamp(0, over.get_width());
			y = y.clamp(0, over.get_height());
			w = int.min(w, over.get_width() - x);
			h = int.min(h, over.get_height() - y);
			this.rect.margin_start = x;
			this.rect.margin_top = y;
			this.rect.set_size_request(w, h);
			this.rect.visible = true;
			Graphene.Rect sel = {};
			sel.init(x, y, w, h);
			// a row of a table is several cells: it is in if any of them is
			each_row(area, (row) => {
				if (row.item != null) row.item.marked = false;
			});
			each_row(area, (row) => {
				Graphene.Rect b = {};
				if (row.item != null && row.compute_bounds(over, out b) && sel.intersection(b, null)) row.item.marked = true;
			});
			view.restyle_marks();
		});
		drag.drag_end.connect((dx, dy) => {
			// a plain click on empty space clears the selection
			if (this.active && !this.on_row && dx.abs() < 4 && dy.abs() < 4) view.clear_marks();
			this.active = false;
			this.rect.visible = false;
		});
		area.add_controller(drag);
	}
}

// ---- what is remembered ------------------------------------------------

// `:: set remember=KEY': the choices of the user, kept between runs
namespace State {
	string path(string key) {
		string? dir = Environment.get_variable("XDG_STATE_HOME");
		if (dir == null || !Path.is_absolute(dir)) dir = Path.build_filename(Environment.get_home_dir(), ".local", "state");
		return Path.build_filename(dir, "ntrm", "view-" + key);
	}

	public void load(string key, HashTable<string, string> into) {
		if (!Lex.valid_id(key)) return;
		string text;
		try {
			FileUtils.get_contents(path(key), out text);
		} catch (FileError e) {
			return;
		}
		if (text.length > 4096) return;
		foreach (var l in text.split("\n")) {
			int eq = l.index_of_char('=');
			if (eq > 0) into[l.substring(0, eq)] = l.substring(eq + 1);
		}
	}

	public void save(string key, HashTable<string, string> values) {
		if (!Lex.valid_id(key)) return;
		var b = new StringBuilder();
		values.foreach((k, v) => b.append_printf("%s=%s\n", k, v));
		string file = path(key);
		DirUtils.create_with_parents(Path.get_dirname(file), 0700);
		try {
			FileUtils.set_contents(file, b.str);
		} catch (FileError e) {}
	}
}
