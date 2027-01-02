// A view: the items of one list, grid, table, bar, text, image or terminal,
// with its search box, path, sidebar, preview, dialog, note and status line.

class View : Gtk.Box {
	public string view_name;
	public unowned Stage screen;

	private HashTable<string, string> cfg = new HashTable<string, string>(str_hash, str_equal);
	public GenericArray<Item> items = new GenericArray<Item>();
	private HashTable<string, Item> by_id = new HashTable<string, Item>(str_hash, str_equal);
	public bool by_pointer = false;   // the cursor was last moved by it
	public bool leaving = false;   // it has sent its last event, and closes itself
	public GLib.ListStore store = new GLib.ListStore(typeof(Item));
	public Gtk.SingleSelection sel;
	private HashTable<string, string> binds = new HashTable<string, string>(str_hash, str_equal);
	public string[] term_cmd = {};
	public string source_dir = "";

	// widgets, most made on first use
	private Gtk.Overlay ov = new Gtk.Overlay();
	private Gtk.Box col = vbox();
	private Gtk.Label header_lbl;
	private Gtk.Box bar = hbox(8);
	private Gtk.Label prompt_lbl;
	private Gtk.Entry entry;
	private Gtk.Box itembar = hbox(4);   // `:: item ... at=toolbar'
	// Alt+letter of the toolbar buttons: the item, and its letter's label
	private HashTable<string, Item> alt_items = new HashTable<string, Item>(str_hash, str_equal);
	private GenericArray<Gtk.Label> alt_labels = new GenericArray<Gtk.Label>();
	private bool alt_held = false;
	private Tools tools;
	private PathBar? pathbar = null;
	private Gtk.Box shell = hbox();
	private Tasks? tasks = null;
	private Gtk.Box status = hbox(12);
	private Gtk.Label status_right;
	private Gtk.Box empty_box = vbox(12);
	private IconPic empty_img = new IconPic();
	private HashTable<string, string> remembered = new HashTable<string, string>(str_hash, str_equal);
	private bool search_open = false;
	private bool editing_path = false;
	private bool searching = true;
	private bool setting_text = false;
	private Gtk.Popover? menu = null;
	private Gtk.Box? note_box = null;
	private Gtk.Button? note_action = null;
	private string note_id_name = "";
	private Gtk.Box mid = hbox();
	private Gtk.Box holder = vbox();     // content, with or without preview
	private Layout? layout = null;
	private Preview? preview = null;
	private Split? preview_split = null;
	private bool preview_down = false;
	private SidePane? side = null;
	private Grip? side_grip = null;
	private bool side_hidden = false;
	private Gtk.Label status_lbl;
	private Gtk.Label empty_lbl;
	private Dialog? dialog = null;
	private Gtk.Label? note_lbl = null;
	private uint note_id = 0;

	private uint refresh_id = 0;
	private bool rebuild = true;          // the layout itself must be made again
	private bool full = true;             // refilter everything
	private ulong theme_sig = 0;
	private string marked_for = "";       // the query the rows show matches of
	private int appended = 0;             // items not yet in the store
	private bool rebind = false;          // the same items must be drawn anew
	private GenericArray<Item>? incoming = null; // an `items list=' block
	private string list_name = "";
	private bool stay_once = false;       // the same list again: do not scroll
	private bool cursor_dirty = false;
	private uint preview_id = 0;
	private bool cursor_applied = false;
	private int seq = 0;
	public bool closed = false;
	private Sources? sources = null;

	// buttons pinned below the items (`at=footer'); the cursor walks into them
	private Gtk.Box footer = vbox();
	private Item[] foot_items = {};
	private Gtk.Widget[] foot_cells = {};
	private int foot_at = -1;

	private bool nav = false;             // arrows move among the items, not in the query
	private bool keep_once = false;
	private Search search_run;

	// the size of the view, and what a small one does with its panes
	private Gtk.DrawingArea probe = new Gtk.DrawingArea();
	private Gtk.Box drawer = hbox();
	private Gtk.Box scrim = hbox();
	private bool narrow = false;
	private int view_w = 0;
	private int view_h = 0;
	private uint adapt_id = 0;

	public View(Stage screen, string name) {
		Object(orientation: Gtk.Orientation.VERTICAL);
		this.screen = screen;
		this.view_name = name;
		this.add_css_class("ntview");
		this.hexpand = true;
		this.vexpand = true;

		this.sel = new Gtk.SingleSelection(this.store);
		this.sel.autoselect = true;
		this.sel.notify["selected"].connect(() => {
			this.leave_footer();
			this.cursor_moved();
		});

		this.header_lbl = label("", "header");
		// text from outside must not widen the window
		this.header_lbl.ellipsize = Pango.EllipsizeMode.END;
		this.header_lbl.visible = false;
		this.prompt_lbl = label("", "prompt");
		this.entry = new Gtk.Entry();
		this.entry.hexpand = true;
		this.entry.add_css_class("search");
		var back = new Gtk.GestureClick();
		back.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		back.pressed.connect((n, x, y) => this.set_nav(false));
		this.entry.add_controller(back);
		this.search_run = new Search(this);
		// colors of ANSI sequences are in the text of the rows
		this.theme_sig = Theme.now().changed.connect(() => {
			if (this.layout != null) each_row(this.layout.widget, (row) => row.repaint());
			this.refresh_soon();
			this.cursor_moved();
		});
		this.entry.changed.connect(() => {
			this.set_nav(false);
			this.leave_footer();
			if (this.setting_text || this.editing_path) return;
			this.search_run.query(this.entry.text);
			this.full = true;
			this.cfg["query"] = this.entry.text;
			this.refresh_soon();
			if (this.reports("query")) this.emit(new Event("query").key("view", this.view_name).value(this.entry.text));
		});
		this.bar.add_css_class("actionbar");
		this.tools = new Tools(this);
		this.bar.append(this.prompt_lbl);
		this.bar.append(this.tools.start);
		this.bar.append(this.entry);
		this.bar.append(this.itembar);
		this.bar.append(this.tools.end);
		this.holder.hexpand = true;
		this.holder.vexpand = true;
		this.mid.vexpand = true;
		this.mid.append(this.holder);
		this.status_lbl = label("", "status-left");
		this.status_lbl.ellipsize = Pango.EllipsizeMode.END;
		this.status_lbl.hexpand = true;
		this.status_right = label("", "status-right");
		this.status_right.ellipsize = Pango.EllipsizeMode.START;
		this.status.add_css_class("statusbar");
		this.status.append(this.status_lbl);
		this.status.append(this.status_right);
		this.status.visible = false;
		this.empty_lbl = new Gtk.Label("");
		this.empty_img.pixel_size = 64;
		this.empty_box.add_css_class("empty");
		this.empty_box.halign = this.empty_box.valign = Gtk.Align.CENTER;
		this.empty_box.append(this.empty_img);
		this.empty_box.append(this.empty_lbl);
		this.empty_box.visible = false;
		this.empty_box.can_target = false;

		this.col.hexpand = true;
		this.col.append(this.header_lbl);
		this.col.append(this.bar);
		this.col.append(this.mid);
		this.col.append(this.status);
		this.shell.append(this.col);
		this.footer.add_css_class("footer");
		this.footer.visible = false;
		this.col.insert_child_after(this.footer, this.mid);
		this.ov.child = this.shell;
		this.probe.can_target = false;
		this.probe.resize.connect((w, h) => {
			this.view_w = w;
			this.view_h = h;
			if (this.adapt_id != 0 || this.closed) return;
			this.adapt_id = Idle.add(() => {
				this.adapt_id = 0;
				this.adapt();
				return false;
			});
		});
		this.ov.add_overlay(this.probe);
		this.scrim.add_css_class("scrim");
		this.scrim.hexpand = true;
		var away = new Gtk.GestureClick();
		away.pressed.connect((n, x, y) => this.close_drawer());
		this.scrim.add_controller(away);
		this.drawer.add_css_class("drawer");
		this.drawer.append(this.scrim);
		this.drawer.visible = false;
		this.ov.add_overlay(this.drawer);
		this.ov.add_overlay(this.empty_box);
		this.ov.vexpand = true;
		this.ov.hexpand = true;
		this.append(this.ov);
		new Rubber(this, this.ov, this.holder);

		// the side buttons of a mouse, and the menu of the empty space
		var side_buttons = new Gtk.GestureClick();
		side_buttons.button = 0;
		side_buttons.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		side_buttons.pressed.connect((n, x, y) => {
			uint b = side_buttons.get_current_button();
			if (b == 8 || b == 9) this.press("mouse-%u".printf(b));
		});
		this.add_controller(side_buttons);
		var right = new Gtk.GestureClick();
		right.button = 3;
		right.pressed.connect((n, x, y) => {
			// or the release of this click closes the menu again
			if (this.empty_menu(x, y)) right.set_state(Gtk.EventSequenceState.CLAIMED);
		});
		this.holder.add_controller(right);
		add_long_press(this.holder, (x, y) => this.empty_menu(x, y));

		this.reset_binds();

		var keys = new Gtk.EventControllerKey();
		keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		keys.key_pressed.connect((val, code, state) => this.on_key(val, state));
		keys.key_released.connect((val) => {
			if (val == Gdk.Key.Alt_L || val == Gdk.Key.Alt_R) this.show_mnemonics(false);
		});
		this.add_controller(keys);
		var focus = new Gtk.EventControllerFocus();
		focus.leave.connect(() => this.show_mnemonics(false));
		this.add_controller(focus);
		this.focusable = true;
		this.refresh_soon();
	}

	// the menu of the empty space, if this is empty space
	private bool empty_menu(double x, double y) {
		string name = this.get_str("menu-empty");
		if (this.dialog != null) return false;
		// a click on an item itself does not come here
		var row = row_at(this.holder, x, y);
		if (row != null) {
			Graphene.Point at = { (float) x, (float) y }, p;
			if (!this.holder.compute_point(row, at, out p)) return false;
			row.beside(p.x, p.y);
			return true;
		}
		if (name == "") return false;
		this.clear_marks();
		this.popup_point(name, this.holder, x, y);
		return true;
	}

	// the default keys and those of the init file (`:: unbind all')
	private bool entry_has_selection() {
		int from, to;
		return this.entry.get_selection_bounds(out from, out to);
	}

	private bool entry_wants_delete() {
		return this.entry_has_selection() ||
		       this.entry.cursor_position < this.entry.text.char_count();
	}

	public void reset_binds() {
		this.binds.remove_all();
		string[] d = {
			"enter", "accept", "esc", "abort", "ctrl-c", "abort", "up", "up", "down", "down",
			"ctrl-p", "up", "ctrl-n", "down", "page-up", "page-up", "page-down", "page-down",
			"tab", "toggle", "shift-tab", "up", "ctrl-a", "toggle-all", "f9", "toggle-side",
			"ctrl-plus", "zoom-in", "ctrl-equal", "zoom-in", "ctrl-minus", "zoom-out",
			"shift-up", "preview-up", "shift-down", "preview-down", "ctrl-0", "zoom-reset",
			"menu", "context-menu", "shift-f10", "context-menu"
		};
		for (int i = 0; i < d.length; i += 2) this.binds[d[i]] = d[i + 1];
		screen.binds.foreach((k, v) => { this.binds[k] = v; });
	}

	public void destroy_view() {
		this.closed = true;
		if (this.theme_sig != 0) SignalHandler.disconnect(Theme.now(), this.theme_sig);
		this.theme_sig = 0;
		if (this.refresh_id != 0) Source.remove(this.refresh_id);
		if (this.preview_id != 0) Source.remove(this.preview_id);
		if (this.adapt_id != 0) Source.remove(this.adapt_id);
		this.adapt_id = 0;
		this.search_run.stop();
		if (this.note_id != 0) Source.remove(this.note_id);
		this.refresh_id = this.preview_id = this.note_id = 0;
		if (this.sources != null) this.sources.stop();
		if (this.preview != null) this.preview.stop();
		if (this.dialog != null) this.dialog.stop();
		if (this.layout != null) this.layout.stop();
		if (this.tasks != null) this.tasks.stop();
		if (this.menu != null) this.menu.popdown();
	}

	// ---- settings ------------------------------------------------------

	public string get_str(string k, string def = "") {
		return this.cfg.contains(k) ? this.cfg[k] : def;
	}
	public bool get_on(string k, bool def = false) {
		if (!this.cfg.contains(k)) return def;
		var v = this.cfg[k];
		return v == "on" || v == "yes" || v == "true" || v == "1";
	}
	public string layout_name() { return this.get_str("layout", "list"); }
	public bool is_files() { return this.get_on("files"); }
	public bool stays() { return this.get_on("stay", this.layout_name() == "bar" || this.layout_name() == "term"); }
	public bool ansi() { return this.get_on("ansi", this.screen.ansi_default); }
	public int field(string k) { return this.cfg.contains("fields") ? int.max(1, int.parse(this.get_str(k, "1"))) : 0; }
	public string base_dir() {
		string b = this.get_str("base", this.source_dir);
		return b == "" ? Environment.get_current_dir() : b;
	}
	// what an item stands for: with colours on, without the codes that paint it
	public string value_of(Item it) {
		string v = it.get_value(this.field("value"));
		return it.value == null && v.index_of_char(27) >= 0 && this.ansi() ? ansi_strip(v) : v;
	}
	public string full_path(Item it) {
		string v = this.value_of(it);
		return Path.is_absolute(v) ? v : Path.build_filename(this.base_dir(), v);
	}
	private bool reports(string what) {
		foreach (var w in this.get_str("report").split(",")) if (w == what) return true;
		return false;
	}
	public int icon_size() {
		int z = int.parse(this.remembered["zoom-" + this.layout_name()] ?? "0");
		int s = z > 0 ? z : int.parse(this.get_str("icon-size", "0"));
		if (s > 0) return s.clamp(8, 512);
		if (this.layout_name() == "mosaic") return 128;
		return this.layout_name() == "grid" ? (this.is_files() ? 64 : 48) : this.layout_name() == "bar" ? 18 : 20;
	}

	// a choice of the user: kept for the next run if `remember' is set
	private void remember(string k, string v) {
		this.remembered[k] = v;
		string key = this.get_str("remember");
		if (key != "" && this.screen.host.can_run()) State.save(key, this.remembered);
	}

	private void restore() {
		if (!this.screen.host.can_run()) return;
		State.load(this.get_str("remember"), this.remembered);
		foreach (unowned string k in new string[] { "layout", "sort" }) {
			if (this.remembered[k] != null) this.cfg[k] = this.remembered[k];
		}
		this.side_hidden = this.remembered["side"] == "off";
		this.rebuild = true;
	}

	private void set_layout(string name) {
		if (this.reports("layout")) {
			// the script keeps it, shown at once all the same
			if (this.layout_name() != name) this.emit(new Event("layout").key("view", this.view_name).key("name", name));
		} else this.remember("layout", name);
		this.cfg["layout"] = name;
		this.rebuild = true;
		this.refresh_soon();
	}

	// `sort COLUMN': again to turn the order round
	public void sort_by(string column, bool desc) {
		string v = column + (desc ? ":desc" : "");
		if (this.get_str("sort", "none") == v) return;
		if (this.reports("sort")) {
			// the script sorts, and says so with `sort='
			var e = new Event("sort").key("view", this.view_name).key("name", v);
			var picked = this.chosen();
			foreach (unowned string x in picked.data) e.value(x);
			this.emit(e);
			return;
		}
		this.cfg["sort"] = v;
		this.remember("sort", v);
		this.full = true;
		this.refresh_soon();
	}

	// the order to put the items in: with `report=sort' they come sorted, and
	// `sort' only says how
	private string own_sort() {
		return this.reports("sort") ? "none" : this.get_str("sort", "none");
	}

	private const string[] KEYS = SET_KEYS;

	// settings that come with a list, in force together with its items
	public void apply_with(Cmd c) {
		var own = new Cmd();
		c.kv.foreach((k, v) => {
			if (k != "list") own.kv[k] = v;
		});
		if (own.kv.size() > 0) this.apply_set(own);
	}

	public void apply_set(Cmd c) {
		c.kv.foreach((k, v) => {
			if (!(k in KEYS)) {
				this.screen.report_error("unknown setting " + k);
				return;
			}
			string old = this.get_str(k);
			this.cfg[k] = v;
			if (old == v) return;
			switch (k) {
			case "gap": case "symbol-font", "symbol-pad": case "label-width": case "label-at": case "grid-columns": case "max-columns": case "layout": case "files": case "columns": case "icon-size": case "thumbs": case "ansi":
			case "multi":
				this.rebuild = true;
				break;
			case "fields": case "label": case "value":
				this.rebind = true;
				foreach (unowned Item it in this.items.data) this.split_fields(it);
				this.full = true;
				break;
			case "query":
				this.editing_path = false;
				this.entry.text = v;
				this.entry.set_position(-1);
				this.search_open = v != "";
				this.full = true;
				break;
			case "preview": case "preview-at": case "preview-size": case "preview-as":
				this.drop_preview();
				break;
			case "base":
				this.rebuild = true;
				break;
			case "path": case "path-home":
				this.make_crumbs();
				break;
			case "remember":
				this.restore();
				break;
			case "side-active":
				if (this.side != null) this.side.set_active(v);
				break;
			case "side":
				this.side_hidden = v == "off";
				this.show_side();
				break;
			case "closes":
				if (v == "window") this.add_css_class("pane");
				else this.remove_css_class("pane");
				break;
			case "side-below": case "preview-below":
				this.adapt_soon();
				break;
			case "search-at":
				this.col.remove(this.bar);
				if (v == "bottom") this.col.insert_child_after(this.bar, this.footer);
				else this.col.insert_child_after(this.bar, this.header_lbl);
				break;
			case "cursor":
				this.cursor_applied = false;
				this.cursor_dirty = true;
				break;
			default:
				this.full = true;
				break;
			}
		});
		this.refresh_soon();
	}

	// ---- items ---------------------------------------------------------

	private void split_fields(Item it) {
		string f = this.get_str("fields");
		it.fields = f == "" ? null : it.text.split(f == "tab" ? "\t" : f);
	}

	public void add_item(Item it) {
		if (this.items.length >= Limit.ITEMS) return;
		if (this.cfg.contains("fields")) this.split_fields(it);
		if (this.incoming != null) {
			if (this.incoming.length < Limit.ITEMS) this.incoming.add(it);
			return;
		}
		if (it.id != "" && this.by_id.contains(it.id)) {
			var old = this.by_id[it.id];
			uint at;
			if (this.items.find(old, out at)) {
				it.order = old.order;
				it.marked = old.marked;
				this.items[(int) at] = it;
				this.by_id[it.id] = it;
				// same place in the store, without a refilter
				uint pos;
				if (this.store.find(old, out pos)) this.store.splice(pos, 1, { it });
				else this.full = true;
				this.refresh_soon();
				return;
			}
		}
		it.order = this.seq++;
		if (it.id != "") this.by_id[it.id] = it;
		this.items.add(it);
		this.appended++;
		this.refresh_soon();
	}

	public HashTable<string, Group> groups = new HashTable<string, Group>(str_hash, str_equal);
	public GenericArray<Group> group_list = new GenericArray<Group>();

	// before its items
	public void add_group(Group g) {
		if (this.groups.contains(g.name) || this.group_list.length >= Limit.ITEMS) return;
		this.groups[g.name] = g;
		this.group_list.add(g);
	}

	public void add_text(string text) {
		var it = new Item();
		it.text = text;
		this.add_item(it);
	}

	public void delete_ids(Cmd c) {
		foreach (unowned string id in c.args.data) {
			var it = this.by_id.take(id);
			if (it == null) continue;
			this.items.remove(it);
		}
		this.full = true;
		this.refresh_soon();
	}

	// `items list=NAME': collect the block, then swap it in at once
	public void begin_list() {
		this.incoming = new GenericArray<Item>();
	}

	// The same NAME as last time is the same list again: items that did not
	// change stay the same objects, so the view does not move
	public void end_list(string name) {
		if (this.incoming == null) return;
		var next = (owned) this.incoming;
		bool same = name == this.list_name && this.items.length > 0;
		if (!same) {
			this.clear();
			this.list_name = name;
			// a `query=' sent with the list stays, as after `clear'
			string q = this.get_str("query");
			if (q != "") {
				this.entry.text = q;
				this.entry.set_position(-1);
				this.search_open = true;
			}
			foreach (unowned Item it in next.data) this.add_item(it);
			return;
		}
		var old = new HashTable<string, Queue<Item>>(str_hash, str_equal);
		foreach (unowned Item it in this.items.data) {
			string k = it.signature();
			unowned Queue<Item>? q = old[k];
			if (q == null) {
				old[k] = new Queue<Item>();
				q = old[k];
			}
			q.push_tail(it);
		}
		bool files = this.is_files();
		this.items.length = 0;
		this.by_id.remove_all();
		this.seq = 0;
		for (int i = 0; i < next.length; i++) {
			var it = next[i];
			unowned Queue<Item>? q = old[it.signature()];
			var was = q == null ? null : q.pop_head();
			if (was != null && !(files && was.outdated(this.full_path(was)))) it = was;
			it.order = this.seq++;
			if (it.id != "") this.by_id[it.id] = it;
			this.items.add(it);
		}
		this.appended = 0;
		this.full = true;
		this.keep_once = true;
		this.stay_once = true;
		// a cursor asked for with this list may name an item it brings
		if (this.cursor_dirty) this.cursor_applied = false;
		this.cursor_dirty = false;
		this.refresh_soon();
	}

	public void clear() {
		this.list_name = "";
		this.items.length = 0;
		this.by_id.remove_all();
		this.groups.remove_all();
		this.group_list.length = 0;
		this.appended = 0;
		this.full = true;
		this.cursor_applied = false;
		this.search_open = false;
		this.editing_path = false;
		if (this.layout != null) this.layout.clear();
		this.refresh_soon();
	}

	public void set_source(Cmd c) {
		if (this.sources == null) this.sources = new Sources(this);
		this.sources.start(c);
	}

	// ---- refresh: once for a burst of lines ----------------------------

	public void refresh_soon() {
		if (this.refresh_id != 0 || this.closed) return;
		this.refresh_id = Idle.add(() => {
			this.refresh_id = 0;
			this.refresh();
			return false;
		}, Priority.HIGH_IDLE + 10);
	}

	public void refresh() {
		if (this.closed) return;
		string lay = this.layout_name();
		if (this.rebuild) this.make_layout();

		this.searching = this.get_str("search", lay == "list" || lay == "grid" || lay == "mosaic" || lay == "table" ? "fuzzy" : "off") != "off";
		bool paths = this.get_str("path") != "";
		bool search_shown = paths ? this.search_open || this.editing_path || this.entry.text != "" : this.searching;
		bool take = search_shown && !this.entry.visible && this.dialog == null && this.get_root() != null &&
			(this.has_focus || this.get_focus_child() != null);
		this.entry.visible = search_shown;
		// it came in the place of the path bar: what is typed goes to it
		if (take) this.entry.grab_focus_without_selecting();
		if (this.pathbar != null) this.pathbar.visible = paths && !search_shown;
		this.entry.placeholder_text = this.get_str("placeholder");
		this.prompt_lbl.label = this.get_str("prompt");
		this.prompt_lbl.visible = this.prompt_lbl.label != "";
		this.header_lbl.label = this.get_str("header");
		this.header_lbl.visible = this.header_lbl.label != "";

		if (this.one_click()) this.add_css_class("single");
		else this.remove_css_class("single");
		this.update_toolbar();
		this.update_footer();
		this.tools.build();
		// a view that only holds a question or a note has no search box
		bool bare = this.items.length == 0 && this.sources == null && !paths && this.tools.empty() &&
			(this.dialog != null || this.note_id != 0);
		this.bar.visible = lay != "bar" && !bare && (search_shown || paths || !this.tools.empty() ||
			this.prompt_lbl.visible || this.itembar.get_first_child() != null);

		// (hidden it would not count for the size of the window)
		this.holder.opacity = bare ? 0 : 1;

		var before = this.current();
		if (this.full || this.query_text() != "" || this.own_sort() != "none") {
			if (this.full || this.appended > 0) this.refilter();
		} else if (this.appended > 0) {
			Item[] add = {};
			for (int i = this.items.length - this.appended; i < this.items.length; i++) {
				if (this.listed(this.items[i], "")) add += this.items[i];
			}
			this.store.splice(this.store.n_items, 0, add);
		}
		this.full = false;
		this.appended = 0;

		if (!this.cursor_applied && this.store.n_items > 0) {
			string cur = this.get_str("cursor");
			if (cur.has_prefix("value:")) {
				for (uint i = 0; i < this.store.n_items; i++) {
					if (this.value_of(((Item) this.store.get_item(i))) == cur.substring(6)) {
						this.sel.selected = i;
						this.cursor_applied = true;
						this.scroll_soon();
						break;
					}
				}
			} else if (cur.has_prefix("id:")) {
				for (uint i = 0; i < this.store.n_items; i++) {
					if (((Item) this.store.get_item(i)).id == cur.substring(3)) { this.sel.selected = i; this.cursor_applied = true; }
				}
			} else if (cur != "") {
				this.sel.selected = (uint) int.parse(cur).clamp(0, (int) this.store.n_items - 1);
				this.cursor_applied = true;
			}
		}
		if (this.layout != null) this.layout.update();
		this.update_status();
		bool filtered = this.query_text() != "" && this.items.length > 0;
		this.empty_lbl.label = printable(this.get_str(filtered ? "empty-filtered" : "empty", this.get_str("empty")));
		string icon = filtered ? "edit-find-symbolic" : this.get_str("empty-icon");
		this.empty_img.visible = icon != "";
		if (icon != "" && this.empty_img.get_data<string>("name") != icon) {
			this.empty_img.set_data<string>("name", icon);
			this.screen.icons.request(this.empty_img, icon, 64, true);
		}
		this.empty_box.visible = this.store.n_items == 0 && this.empty_lbl.label != "";
		if (before != this.current() || this.preview == null) this.cursor_moved();
		this.screen.content_changed();
	}

	private string query_text() {
		return this.searching && !this.editing_path ? this.entry.text : "";
	}

	// what of a text the query matches; for rows to show it
	public int[] found_in(string text) {
		string q = this.query_text();
		if (q == "" || !this.get_on("highlight", true)) return {};
		return Match.spans(text, q, this.get_str("search", "fuzzy"), q.down() != q);
	}

	private void scroll_soon() {
		Idle.add(() => {
			if (!this.closed && this.layout != null && this.sel.selected < this.store.n_items) this.layout.scroll(this.sel.selected);
			return false;
		});
	}

	private bool listed(Item it, string q) {
		if (it.at == "toolbar" || it.at == "footer") return false;
		return !(q == "" && it.when == "search") && !(q != "" && it.when == "idle");
	}

	// what the search command found for this query
	public void add_found(Item it) {
		this.keep_once = true;
		this.add_item(it);
	}

	public void drop_found() {
		int n = 0;
		for (int i = this.items.length - 1; i >= 0; i--) {
			if (this.items[i].section == 0) continue;
			this.items.remove_index(i);
			n++;
		}
		if (n == 0) return;
		this.full = true;
		this.refresh_soon();
	}

	private void refilter() {
		string q = this.query_text();
		string mode = this.get_str("search", "fuzzy");
		bool smart = q.down() != q;
		int lf = this.field("label");
		GenericArray<Item> hit = new GenericArray<Item>();
		foreach (unowned Item it in this.items.data) {
			if (!this.listed(it, q)) continue;
			// what a search command found has matched already
			it.score = mode == "off" || it.section > 0 ? 0 : Match.score(ansi_strip(it.shown(lf)), q, mode, smart);
			if (it.score >= 0) hit.add(it);
		}
		string sort = this.own_sort();
		bool desc = sort.has_suffix(":desc");
		if (desc) sort = sort.substring(0, sort.length - 5);
		bool dirs_first = this.get_str("group") == "dirs";
		if (sort != "none" && sort != "") {
			hit.sort_with_data((a, b) => {
				if (dirs_first) {
					bool x = a.is_dir(this.full_path(a)), y = b.is_dir(this.full_path(b));
					if (x != y) return x ? -1 : 1;
				}
				int r = this.compare(a, b, sort);
				return desc ? -r : r;
			});
		} else if (q != "") {
			hit.sort_with_data((a, b) => {
				if (a.section != b.section) return a.section - b.section;
				bool v = a.score >= Match.WHOLE, w = b.score >= Match.WHOLE;
				if (v != w) return v ? -1 : 1;
				if (dirs_first) {
					bool x = a.is_dir(this.full_path(a)), y = b.is_dir(this.full_path(b));
					if (x != y) return x ? -1 : 1;
				}
				return a.score != b.score ? b.score - a.score : a.order - b.order;
			});
		}
		Item[] arr = {};
		foreach (unowned Item it in hit.data) arr += it;
		var keep = q == "" || this.keep_once ? this.current() : null;
		this.keep_once = false;
		// only what differs is replaced: the view keeps its place around the rest
		uint was = this.store.n_items, head = 0, tail = 0;
		if (!this.rebind) {
			while (head < was && head < arr.length && this.store.get_item(head) == arr[head]) head++;
			while (tail < was - head && tail < arr.length - head &&
			       this.store.get_item(was - 1 - tail) == arr[arr.length - 1 - tail]) tail++;
		}
		this.rebind = false;
		bool changed = head != was || was != arr.length;
		if (changed) this.store.splice(head, was - head - tail, arr[head:arr.length - tail]);
		if (q != this.marked_for && this.layout != null) {
			this.marked_for = q;
			each_row(this.layout.widget, (row) => row.highlight());
		}
		uint pos = 0;
		bool found = keep != null && this.store.find(keep, out pos);
		if (!found && keep != null && this.stay_once) {
			// the item under the cursor changed: the one with its value
			for (uint i = 0; i < arr.length && !found; i++) {
				if (this.value_of(arr[i]) == this.value_of(keep)) {
					pos = i;
					found = true;
				}
			}
		}
		if (found) this.sel.selected = pos;
		else if (arr.length > 0) this.sel.selected = 0;
		if (this.layout != null && arr.length > 0 && (changed || !found) && !this.stay_once) this.layout.scroll(this.sel.selected);
		this.stay_once = false;
	}

	private int compare(Item a, Item b, string by) {
		string field = by;
		if (by != "text" && !by.has_prefix("@")) {
			foreach (var spec in Lex.argv(this.get_str("columns"))) {
				var p = spec.split(":");
				if (p.length > 1 && p[0] == by) field = p[1];
			}
		}
		if (field == "@size" || field == "@mtime") {
			double x = a.number(this.full_path(a), field), y = b.number(this.full_path(b), field);
			if (x != y) return x < y ? -1 : 1;
		}
		int k = int.parse(field);
		string s = k > 0 ? a.shown(k) : field.has_prefix("@") ? a.attr(this.full_path(a), field) : a.shown(this.field("label"));
		string t = k > 0 ? b.shown(k) : field.has_prefix("@") ? b.attr(this.full_path(b), field) : b.shown(this.field("label"));
		double x = 0, y = 0;
		if (double.try_parse(s, out x) && double.try_parse(t, out y)) return x < y ? -1 : x > y ? 1 : 0;
		return strcmp(s.casefold().collate_key_for_filename(), t.casefold().collate_key_for_filename());
	}

	private void make_layout() {
		this.rebuild = false;
		if (this.layout != null) {
			this.layout.stop();
			this.drop_preview();
			remove_children(this.holder);
		}
		this.layout = Layout.create(this);
		this.holder.append(this.layout.widget);
		this.full = true;
		if (this.layout.wants_items()) this.layout.clear();
	}

	private void update_footer() {
		Item[] now = {};
		foreach (unowned Item it in this.items.data) if (it.at == "footer") now += it;
		bool same = now.length == this.foot_items.length;
		for (int i = 0; same && i < now.length; i++) same = now[i] == this.foot_items[i];
		if (same) return;
		this.foot_items = now;
		this.foot_cells = {};
		this.foot_at = -1;
		remove_children(this.footer);
		foreach (unowned Item it in now) {
			var item = it;
			var line = hbox(2);
			line.add_css_class("foot");
			var b = flat_button();
			b.hexpand = true;
			b.focusable = false;
			var box = hbox(10);
			if (it.icon != "") {
				var img = new IconPic();
				img.pixel_size = 16;
				this.screen.icons.request(img, it.icon, 16, true);
				box.append(img);
			}
			var name = label(printable(it.text));
			name.ellipsize = Pango.EllipsizeMode.END;
			name.hexpand = true;
			name.xalign = 0;
			box.append(name);
			b.child = box;
			Tips.set(b, it.tip);
			b.clicked.connect(() => this.activate_item(item, 1, "mouse-1"));
			line.append(b);
			// an item with a command and a menu: the button and its arrow
			if (it.menu != "") {
				var more = flat_button("More");
				more.focusable = false;
				more.add_css_class("more");
				more.child = icon_image(this, "go-next-symbolic", 14);
				more.clicked.connect(() => this.popup_at(item.menu, more));
				line.append(more);
			}
			int at = this.foot_cells.length;
			Tips.on_move(line, () => this.point_at_footer(at));
			this.footer.append(line);
			this.foot_cells += line;
		}
		this.footer.visible = now.length > 0;
	}

	// menus and launchers act on one click, files and multiple choice on two
	public bool one_click() {
		string lay = this.layout_name();
		return (lay == "list" || lay == "grid" || lay == "mosaic") && !this.is_files() && !this.get_on("multi");
	}

	// Where one click acts, what is under the pointer is what is selected: one
	// mark, not two
	private bool pointing() {
		if (!this.one_click() || this.leaving || this.menu_open() || this.dialog != null ||
			this.layout != null && this.layout.moving()) return false;
		// of two panes, the one with the keyboard shows its cursor
		if (this.has_css_class("pane") && this.get_focus_child() == null) this.focus_view();
		return true;
	}

	public void point_at(uint pos) {
		if (!this.pointing()) return;
		this.leave_footer();
		if (this.by_pointer && this.sel.selected == pos) return;
		this.by_pointer = true;
		if (pos < this.store.n_items) this.sel.selected = pos;
		if (this.layout != null) this.layout.pointed();
	}

	private void point_at_footer(int at) {
		if (this.pointing() && this.foot_at != at) this.enter_footer(at);
	}

	private void leave_footer() {
		if (this.foot_at < 0) return;
		if (this.foot_at < this.foot_cells.length) this.foot_cells[this.foot_at].remove_css_class("current");
		this.foot_at = -1;
		this.remove_css_class("in-footer");
	}

	private void enter_footer(int at) {
		this.leave_footer();
		this.foot_at = at.clamp(0, this.foot_cells.length - 1);
		this.foot_cells[this.foot_at].add_css_class("current");
		this.add_css_class("in-footer");
	}

	private void set_nav(bool on) {
		this.nav = on;
		if (on) this.entry.add_css_class("navigating");
		else this.entry.remove_css_class("navigating");
	}

	// ---- small views ---------------------------------------------------

	private void adapt_soon() {
		if (this.adapt_id != 0 || this.closed) return;
		this.adapt_id = Idle.add(() => {
			this.adapt_id = 0;
			this.adapt();
			return false;
		});
	}

	private void adapt() {
		if (this.closed || this.view_w <= 0) return;
		bool small = this.view_w < int.parse(this.get_str("side-below", "640"));
		if (small != this.narrow) {
			this.narrow = small;
			this.drawer.visible = false;
			this.place_side();
		}
		if (this.preview != null && this.preview_down != (this.preview_place() == "down") ||
		    this.preview != null && this.preview_place() == "") {
			this.drop_preview();
			this.cursor_moved();
		} else if (this.preview == null && this.preview_place() != "") {
			this.cursor_moved();
		}
		// tighter buttons where every pixel counts
		if (this.view_w < 420) this.add_css_class("small");
		else this.remove_css_class("small");
		if (this.layout != null) this.layout.resized(this.view_w);
	}

	// beside the items if there is room, below them if not, else nowhere
	private string preview_place() {
		string at = this.get_str("preview-at");
		if (this.get_str("preview") == "" || at == "off" || this.remembered["preview"] == "off") return "";
		if (this.view_w <= 0) return at == "down" ? "down" : "right";
		int side_w = this.side != null && !this.narrow && this.side.visible ? this.side.width_request : 0;
		if (at != "down" && this.view_w - side_w >= int.parse(this.get_str("preview-below", "560"))) return "right";
		return this.view_h >= 440 ? "down" : "";
	}

	// docked beside the items, or over them when the view is small
	private void place_side() {
		if (this.side == null) return;
		var at = this.side.get_parent();
		if (this.narrow && at == this.shell) {
			this.shell.remove(this.side);
			this.drawer.prepend(this.side);
			this.side.add_css_class("floating");
		} else if (!this.narrow && at == this.drawer) {
			this.drawer.remove(this.side);
			this.shell.prepend(this.side);
			this.side.remove_css_class("floating");
		}
		this.show_side();
	}

	private void show_side() {
		if (this.side == null) return;
		bool have = this.side.lines > 0;
		this.side.visible = have && (this.narrow || !this.side_hidden);
		this.side_grip.visible = have && !this.narrow && !this.side_hidden;
		if (!have) this.drawer.visible = false;
	}

	public void close_drawer() {
		// after the click that asked for it is over
		Idle.add(() => {
			this.drawer.visible = false;
			return false;
		});
	}

	// columns for a width not allocated yet: to measure a window that fits
	public void tools_changed() {
		this.tools.dirty = true;
		this.refresh_soon();
	}

	public int fit_width() {
		return this.layout != null ? this.layout.fit_width() : 0;
	}

	public void prepare_width(int width) {
		// before the first allocation: or a docked sidebar would widen a small window
		if (this.view_w <= 0 && width > 0) {
			this.narrow = width < int.parse(this.get_str("side-below", "640"));
			if (width < 420) this.add_css_class("small");
			this.place_side();
		}
		if (this.layout != null) this.layout.resized(width);
	}

	private void update_toolbar() {
		var list = new GenericArray<Item>();
		foreach (unowned Item it in this.items.data) if (it.at == "toolbar") list.add(it);
		remove_children(this.itembar);
		this.alt_items.remove_all();
		this.alt_labels = new GenericArray<Gtk.Label>();
		foreach (unowned Item it in list.data) {
			var b = new Gtk.Button();
			var box = hbox(4);
			if (it.icon != "") {
				var img = new IconPic();
				img.pixel_size = 16;
				this.screen.icons.request(img, it.icon, 16, true);
				box.append(img);
			}
			if (it.text != "") box.append(this.mnemonic_label(it));
			b.child = box;
			b.has_frame = false;
			Tips.set(b, it.tip);
			var item = it;
			b.clicked.connect(() => this.activate_item(item, 1));
			this.itembar.append(b);
		}
	}

	// The first letter or digit of the name that no other button and no
	// binding has taken: Alt and it press the button
	private Gtk.Label mnemonic_label(Item it) {
		string text = printable(it.text);
		var l = label(text);
		unichar c;
		for (int i = 0, at = 0; text.get_next_char(ref i, out c); at = i) {
			if (!c.isalnum()) continue;
			string key = "alt-" + c.tolower().to_string();
			if (this.alt_items.contains(key) || this.binds.contains(key)) continue;
			this.alt_items[key] = it;
			l.set_data<int>("from", at);
			l.set_data<int>("to", i);
			this.alt_labels.add(l);
			break;
		}
		if (this.alt_held) underline(l, true);
		return l;
	}

	private static void underline(Gtk.Label l, bool on) {
		Pango.AttrList? list = null;
		if (on) {
			list = new Pango.AttrList();
			var u = Pango.attr_underline_new(Pango.Underline.SINGLE);
			u.start_index = l.get_data<int>("from");
			u.end_index = l.get_data<int>("to");
			list.insert((owned) u);
		}
		l.attributes = list;
	}

	// the letters are underlined while Alt is down
	private void show_mnemonics(bool on) {
		if (this.alt_held == on) return;
		this.alt_held = on;
		foreach (unowned Gtk.Label l in this.alt_labels.data) underline(l, on);
	}

	// `%n' shown, `%t' total, `%m' marked, `%c' current, `%?m{..}' only if marked
	private void update_status() {
		string t = this.get_str("status");
		string right = this.get_str("status-right");
		this.status.visible = t != "" || right != "";
		// a list runs to the edge of the view unless a status line is below it
		string lay = this.layout_name();
		if (lay != "bar") this.remove_css_class("bare");
		if (!this.status.visible && (lay == "list" || lay == "grid" || lay == "mosaic" || lay == "table") && this.get_str("label-at") != "right")
			this.add_css_class("flush-end");
		else this.remove_css_class("flush-end");
		if (!this.status.visible) return;
		int m = 0;
		foreach (unowned Item it in this.items.data) if (it.marked) m++;
		int at = t.index_of("%?m{");
		if (at >= 0) {
			int close = t.index_of("}", at);
			if (close > at) t = t.substring(0, at) + (m > 0 ? t.substring(at + 4, close - at - 4) : "") + t.substring(close + 1);
		}
		var cur = this.current();
		t = Lex.sub(t, "%n", this.store.n_items.to_string());
		t = Lex.sub(t, "%t", this.items.length.to_string());
		t = Lex.sub(t, "%m", m.to_string());
		this.status_lbl.label = printable(Lex.sub(t, "%c", cur == null ? "" : ansi_strip(cur.shown(this.field("label")))));
		this.status_right.label = printable(right);
	}

	// ---- cursor and preview --------------------------------------------

	public Item? current() {
		return (Item?) this.sel.selected_item;
	}

	private int64 moved_at = 0;

	private void cursor_moved() {
		if (this.closed) return;
		this.update_status();
		var cur = this.current();
		if (cur != null && this.reports("focus"))
			this.emit(new Event("focus").key("view", this.view_name).value(this.value_of(cur)));
		if (this.get_str("preview") == "" || this.get_str("preview-at") == "off" || this.remembered["preview"] == "off") return;
		if (this.preview_id != 0) Source.remove(this.preview_id);
		// one step shows its preview at once, a held key only where it stops
		int64 now = get_monotonic_time();
		bool held = now - this.moved_at < 150 * 1000;
		this.moved_at = now;
		this.preview_id = Timeout.add(held ? 80 : 10, () => {
			this.preview_id = 0;
			this.show_preview();
			return false;
		});
	}

	private void show_preview() {
		var cur = this.current();
		if (cur == null || this.layout == null) return;
		string place = this.preview_place();
		if (place == "") return;
		if (this.preview == null) {
			this.preview_down = place == "down";
			this.preview = new Preview(this, this.get_str("preview-as") == "term");
			int percent = int.parse(this.remembered["preview-share"] ?? this.get_str("preview-size", "32"));
			double share = percent.clamp(10, 90) / 100.0;
			var lw = this.layout.widget;
			this.holder.remove(lw);
			this.preview_split = new Split(lw, this.preview, this.preview_down, this.preview_down ? double.min(share, 0.4) : share);
			this.preview_split.make_resizable();
			var split = this.preview_split;
			split.resized.connect(() => this.remember("preview-share", "%d".printf((int) (split.share * 100 + 0.5))));
			this.holder.append(this.preview_split);
		}
		this.preview.show_value(Lex.expand(Lex.argv(this.get_str("preview")), this.value_of(cur)),
			this.base_dir());
	}

	private void drop_preview() {
		if (this.preview == null) return;
		this.preview.stop();
		this.preview_split.release();
		remove_children(this.holder);
		this.holder.append(this.layout.widget);
		this.preview = null;
		this.preview_split = null;
	}

	private void toggle_preview() {
		bool off = this.remembered["preview"] != "off";
		this.remember("preview", off ? "off" : "on");
		if (off) this.drop_preview();
		else this.cursor_moved();
	}

	// ---- path and sidebar ----------------------------------------------

	private void make_crumbs() {
		if (this.pathbar == null) {
			this.pathbar = new PathBar(this);
			this.bar.insert_child_after(this.pathbar, this.tools.start);
		}
		string path = this.get_str("path");
		this.pathbar.visible = path != "";
		if (path != "") this.pathbar.show_path(path, this.get_str("path-home"));
	}

	public void set_side(GenericArray<string> lines) {
		if (this.side == null) {
			this.side = new SidePane(this);
			this.side_grip = new Grip(this.shell, false);
			this.side_grip.add_css_class("beside-side");
			this.shell.prepend(this.side_grip);
			this.shell.prepend(this.side);
			int width = int.parse(this.remembered["side-width"] ?? "0");
			if (width > 0) this.side.width_request = width.clamp(120, 600);
			this.side_grip.moved.connect((x, y) => {
				// the items keep some room
				int most = int.max(120, int.min(600, this.shell.get_width() - 240));
				this.side.width_request = ((int) x).clamp(120, most);
			});
			this.side_grip.done.connect(() => this.remember("side-width", "%d".printf(this.side.width_request)));
		}
		this.side.set_lines(lines, this.get_str("side-active"));
		this.place_side();
	}

	public void set_task(Cmd c) {
		if (this.tasks == null) {
			this.tasks = new Tasks(this);
			this.col.insert_child_after(this.tasks, this.mid);
		}
		this.tasks.set_cmd(c);
	}

	public void set_tool(Cmd c) {
		this.tools.set_cmd(c);
		this.refresh_soon();
	}

	public void type(string text) {
		this.focus_view();
		this.entry.text += text;
		this.entry.set_position(-1);
	}

	private void open_search(string typed) {
		this.editing_path = false;
		this.search_open = true;
		this.refresh();
		this.entry.grab_focus_without_selecting();
		if (typed != "") {
			this.entry.text += typed;
			this.entry.set_position(-1);
		}
	}

	private void edit_path() {
		if (this.get_str("path") == "") return;
		this.editing_path = true;
		this.entry.text = this.get_str("path");
		this.refresh();
		this.entry.grab_focus();
	}

	// back to the path bar
	private void close_search() {
		bool was = this.query_text() != "";
		this.editing_path = false;
		this.search_open = false;
		this.setting_text = true;
		this.entry.text = "";
		this.setting_text = false;
		this.cfg["query"] = "";
		this.full = this.full || was;
		this.refresh();
		this.focus_view();
	}

	// ---- dialog, note, popup -------------------------------------------


	public void ask(Cmd c, GenericArray<string>? block = null) {
		// `:: ask ID close' takes a question back
		if (c.arg(1) == "close") {
			if (this.dialog != null && this.dialog.id == c.arg(0)) {
				this.close_dialog();
				this.focus_view();
			}
			return;
		}
		if (this.menu != null) this.menu.popdown();
		this.close_dialog();
		this.dialog = new Dialog(this, c, block);
		this.ov.add_overlay(this.dialog);
		this.refresh_soon();
		Idle.add(() => {
			if (this.dialog != null) this.dialog.focus_it();
			return false;
		});
	}

	public void answered(string id, bool ok, string? text, string? button = null) {
		var e = new Event("answer").key("id", id).key("button", button ?? (ok ? "ok" : "cancel"));
		if (ok && text != null) e.value(text);
		this.close_dialog();
		this.emit(e);
		if (this.items.length == 0 && !this.stays()) this.screen.close_view(this);
		else this.focus_view();
	}

	private void close_dialog() {
		if (this.dialog == null) return;
		this.dialog.stop();
		this.ov.remove_overlay(this.dialog);
		this.dialog = null;
	}

	// `:: note TEXT [kind=error] [id=ID action=LABEL] [timeout=MS]'
	public void note(string text, bool error, string id = "", string action = "", int ms = 0) {
		if (this.note_box == null) {
			this.note_box = hbox(10);
			this.note_box.add_css_class("note");
			this.note_box.halign = Gtk.Align.CENTER;
			this.note_box.valign = Gtk.Align.END;
			this.note_lbl = new Gtk.Label("");
			this.note_lbl.wrap = true;
			this.note_lbl.max_width_chars = 60;
			this.note_box.append(this.note_lbl);
			this.note_action = flat_button();
			this.note_action.add_css_class("note-action");
			this.note_action.clicked.connect(() => {
				this.note_box.visible = false;
				this.emit_name(this.note_id_name);
			});
			this.note_box.append(this.note_action);
			this.ov.add_overlay(this.note_box);
		}
		this.note_lbl.label = printable(text);
		this.note_id_name = id;
		this.note_action.visible = action != "" && Lex.valid_id(id);
		this.note_action.label = printable(action);
		this.note_box.can_target = this.note_action.visible;
		if (error) this.note_box.add_css_class("error");
		else this.note_box.remove_css_class("error");
		this.note_box.visible = true;
		if (this.note_id != 0) Source.remove(this.note_id);
		this.note_id = Timeout.add(ms > 0 ? ms.clamp(500, 60000) : 2500, () => {
			this.note_id = 0;
			this.note_box.visible = false;
			// a view that only held the note goes with it
			if (this.items.length == 0 && this.dialog == null && this.cfg.size() == 0 && this.sources == null)
				this.screen.close_view(this);
			return false;
		});
	}

	public bool menu_open() {
		return this.menu != null && this.menu.visible;
	}

	public void popup(string name) {
		Gtk.Widget? row = this.layout == null ? null : this.layout.cursor_widget();
		if (row != null) this.popup_point(name, row, 30, row.get_height() / 2.0);
		else this.popup_point(name, this.ov, this.ov.get_width() / 3.0, this.ov.get_height() / 3.0);
	}

	public void popup_at(string name, Gtk.Widget w) {
		this.popup_point(name, w, w.get_width() / 2.0, w.get_height());
	}

	public void popup_point(string name, Gtk.Widget from, double x, double y) {
		var lines = this.screen.menus[name];
		if (lines == null) {
			this.screen.report_error("no menu " + name);
			return;
		}
		// a view that is not on screen has nothing to hang a menu on
		if (this.closed || !from.get_mapped()) return;
		if (this.menu != null) this.menu.popdown();
		var values = this.chosen();
		bool any_dir = false;
		string first = values.length > 0 ? values[0] : "";
		if (this.is_files()) {
			foreach (unowned string v in values.data) {
				string p = Path.is_absolute(v) ? v : Path.build_filename(this.base_dir(), v);
				if (FileUtils.test(p, FileTest.IS_DIR)) any_dir = true;
			}
		}
		Item? target = this.current();
		var pop = new Gtk.Popover();
		var box = vbox();
		bool gap = false, something = false;
		foreach (unowned string line in lines.data) {
			var m = new MenuEntry(line);
			if (m.separator) {
				gap = something;
				continue;
			}
			if (!m.applies((int) values.length, any_dir, first)) continue;
			if (gap) box.append(new Gtk.Separator(Gtk.Orientation.HORIZONTAL));
			gap = false;
			something = true;
			var b = flat_button();
			b.focus_on_click = true;
			var inner = hbox(8);
			var check = label(m.checked || this.in_force(m.act) ? "✓" : "", "check");
			check.width_chars = 1;
			Gtk.Widget mark = check;
			if (m.icon != "") {
				var img = new IconPic();
				img.pixel_size = 16;
				this.screen.icons.request(img, m.icon, 16, true);
				mark = img;
			}
			if (m.confirm != "" && !m.quiet) b.add_css_class("danger");
			var text = label(printable(m.label));
			text.hexpand = true;
			var key = label(printable(m.key), "accel");
			inner.append(mark);
			inner.append(text);
			inner.append(key);
			b.child = inner;
			string id = m.id, act = m.act, run = m.run;
			string ask = m.confirm == "on" ? m.label : m.confirm;
			b.clicked.connect(() => {
				pop.popdown();
				// a command of the entry itself, when this view may run any
				if (run != "" && target != null && this.may_run()) {
					this.run_entry(target, run, act, ask);
					return;
				}
				if (act != "") {
					this.action(act, "menu");
					return;
				}
				var e = new Event("menu").key("name", name).key("entry", id).key("view", this.view_name);
				foreach (unowned string v in values.data) e.value(v);
				this.emit(e);
			});
			box.append(b);
		}
		if (!something) return;
		var sw = new Gtk.ScrolledWindow();
		sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
		sw.propagate_natural_height = true;
		sw.propagate_natural_width = true;
		sw.max_content_height = int.max(120, this.get_height() - 40);
		sw.child = box;
		Gtk.SearchEntry? find = null;
		if (name == this.get_str("menu") || name == this.get_str("menu-empty") ||
		    target != null && name == target.menu) {
			// context menus have a search box
			find = new Gtk.SearchEntry();
			find.search_delay = 0;
			// clear of the first entry: set here, so no theme can close the gap
			find.margin_bottom = 8;
			var all = vbox();
			all.append(find);
			all.append(sw);
			pop.child = all;
			this.filter_menu(find, box, pop);
		} else {
			pop.child = sw;
			// the one with the keyboard is the current one
			for (var w = box.get_first_child(); w != null; w = w.get_next_sibling()) {
				unowned Gtk.Widget b = w;
				if (!(b is Gtk.Button)) continue;
				b.notify["has-focus"].connect(() => {
					if (b.has_focus) b.add_css_class("current");
					else b.remove_css_class("current");
				});
				Tips.on_move(b, () => b.grab_focus());
			}
		}
		pop.has_arrow = false;
		pop.add_css_class("menu");
		Tips.follow(pop);
		pop.set_parent(this.ov);
		Graphene.Point p = {}, q = { (float) x, (float) y };
		if (!from.compute_point(this.ov, q, out p)) p = q;
		Gdk.Rectangle r = { (int) p.x, (int) p.y, 1, 1 };
		pop.pointing_to = r;
		pop.halign = p.x < this.ov.get_width() / 2 ? Gtk.Align.START : Gtk.Align.END;
		pop.closed.connect(() => Idle.add(() => {
			if (this.menu == pop) this.menu = null;
			// GTK may still take it for what is under the pointer, and crashes
			// at the next layout when that has no window: it looks again now
			pop.sensitive = false;
			pop.unparent();
			if (!this.closed && this.dialog == null) this.focus_view();
			return false;
		}));
		this.menu = pop;
		if (find != null) {
			// keep its size while the list gets shorter
			int min, nat, a, b;
			box.measure(Gtk.Orientation.VERTICAL, -1, out min, out nat, out a, out b);
			// it opens below or above the point, wherever there is more room,
			// and must fit there with its search box
			int below = this.ov.get_height() - r.y;
			pop.position = r.y > below ? Gtk.PositionType.TOP : Gtk.PositionType.BOTTOM;
			int high = int.min(nat, int.max(80, int.max(r.y, below) - 64));
			sw.max_content_height = int.max(high, sw.max_content_height);
			sw.min_content_height = high;
			sw.max_content_height = high;
		}
		pop.popup();
		var fc = find != null ? (Gtk.Widget) find : box.get_first_child();
		if (fc != null) fc.grab_focus();
	}

	// typing narrows the entries; Enter runs the marked one, arrows move it
	private void filter_menu(Gtk.SearchEntry find, Gtk.Box box, Gtk.Popover pop) {
		int at = 0;
		Gtk.Button[] shown = {};
		for (var w = box.get_first_child(); w != null; w = w.get_next_sibling()) {
			unowned Gtk.Widget b = w;
			Tips.on_move(b, () => {
				for (int i = 0; i < shown.length; i++) {
					if (shown[i] != b || i == at) continue;
					shown[at].remove_css_class("current");
					tint_entry(shown[at], find.text.down());
					at = i;
					shown[at].add_css_class("current");
					tint_entry(shown[at], find.text.down());
				}
			});
		}
		find.search_changed.connect(() => {
			string q = find.text.down();
			int top = -1;
			shown = {};
			at = 0;
			for (var w = box.get_first_child(); w != null; w = w.get_next_sibling()) {
				var b = w as Gtk.Button;
				if (b == null) {
					w.visible = q == "";   // a separator
					continue;
				}
				b.remove_css_class("current");
				var text = (Gtk.Label) b.child.get_first_child().get_next_sibling();
				int score = Match.score(text.label, q, "fuzzy", false);
				tint_entry(b, q);
				b.visible = score >= 0;
				if (score < 0) continue;
				if (score > top) {
					top = score;
					at = shown.length;
				}
				shown += b;
			}
			if (shown.length == 0) return;
			shown[at].add_css_class("current");
			tint_entry(shown[at], q);
		});
		var keys = new Gtk.EventControllerKey();
		keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		keys.key_pressed.connect((val, code, state) => {
			if (val == Gdk.Key.Escape) {
				pop.popdown();
				return true;
			}
			int step = val == Gdk.Key.Down ? 1 : val == Gdk.Key.Up ? -1 : 0;
			bool enter = val == Gdk.Key.Return || val == Gdk.Key.KP_Enter;
			if (step == 0 && !enter) return false;
			if (shown.length == 0) return true;
			if (enter) {
				shown[at].clicked();
				return true;
			}
			shown[at].remove_css_class("current");
			tint_entry(shown[at], find.text.down());
			at = (at + step + shown.length) % shown.length;
			shown[at].add_css_class("current");
			tint_entry(shown[at], find.text.down());
			Graphene.Rect r = {};
			var sw = box.get_ancestor(typeof(Gtk.ScrolledWindow)) as Gtk.ScrolledWindow;
			if (sw != null && shown[at].compute_bounds(box, out r))
				sw.vadjustment.clamp_page(r.get_y(), r.get_y() + r.get_height());
			return true;
		});
		find.add_controller(keys);
		find.search_changed();
	}

	// the layout or the order a menu entry stands for is the one shown
	private bool in_force(string act) {
		if (act.has_prefix("layout-")) return act.substring(7) == this.layout_name();
		if (!act.has_prefix("sort ")) return false;
		return act.substring(5).strip().replace(":desc", "") == this.get_str("sort", "none").replace(":desc", "");
	}

	private static void tint_entry(Gtk.Button b, string q) {
		var text = (Gtk.Label) b.child.get_first_child().get_next_sibling();
		var t = Theme.now();
		tint_spans(text, Match.spans(text.get_text(), q, "fuzzy", false), b.has_css_class("current") ? t.picked_fg : t.fg);
	}

	// ---- marks ---------------------------------------------------------

	public void restyle_marks() {
		if (this.layout == null) return;
		each_row(this.layout.widget, (row) => {
			if (row.item != null && row.item.marked) row.add_css_class("marked");
			else row.remove_css_class("marked");
		});
		this.update_status();
	}

	public void clear_marks() {
		foreach (unowned Item it in this.items.data) it.marked = false;
		this.restyle_marks();
	}

	// `:: mark <<': the items with these values
	public void mark_values(GenericArray<string> values) {
		var set = new HashTable<string, bool>(str_hash, str_equal);
		foreach (unowned string v in values.data) set[v] = true;
		foreach (unowned Item it in this.items.data) it.marked = set.contains(this.value_of(it));
		this.restyle_marks();
		this.refresh_soon();
	}

	// shift and click: everything from the cursor to `to'
	public void mark_range(uint to) {
		if (!this.get_on("multi") || to >= this.store.n_items) return;
		uint from = this.sel.selected < this.store.n_items ? this.sel.selected : to;
		foreach (unowned Item it in this.items.data) it.marked = false;
		for (uint i = uint.min(from, to); i <= uint.max(from, to); i++) ((Item) this.store.get_item(i)).marked = true;
		this.restyle_marks();
	}

	// ---- events and actions --------------------------------------------

	public void emit(Event e) {
		this.screen.emit_event(e);
	}

	// a header button, a note's button, `:: emit NAME' and `emit' bindings
	public void emit_name(string name, string key = "") {
		var e = new Event("emit").key("name", name).key("view", this.view_name);
		if (key != "") e.key("key", key);
		e.key("at", this.cursor_index().to_string());
		var picked = this.chosen();
		foreach (unowned string v in picked.data) e.value(v);
		this.emit(e);
	}

	private int cursor_index() {
		return this.current() == null ? -1 : (int) this.sel.selected;
	}

	public void focus_view() {
		if (this.get_root() == null) return;   // not on screen
		if (this.dialog != null) this.dialog.focus_it();
		else if (this.layout_name() == "term" && this.layout != null) this.layout.widget.grab_focus();
		else if (this.entry.visible) this.entry.grab_focus_without_selecting();
		else this.grab_focus();
	}

	// marked items, else the one under the cursor
	public GenericArray<string> chosen() {
		var r = new GenericArray<string>();
		if (this.get_on("multi")) {
			foreach (unowned Item it in this.items.data) if (it.marked) r.add(this.value_of(it));
		}
		var cur = this.current();
		if (r.length == 0 && cur != null) r.add(this.value_of(cur));
		return r;
	}

	private void run_item(Item it) {
		string[] argv = Lex.expand(Lex.argv(it.run), this.value_of(it));
		if (argv.length == 0) return;
		if (this.get_str("history") != "")
			History.add(this.get_str("history"), it.data != "" ? it.data : this.value_of(it));
		this.spawn(argv);
	}

	// `{}' is the item's value and `{data}' its data. Each stays inside the
	// argument that names it: there is no shell in between.
	private void run_entry(Item it, string run, string act, string ask) {
		string value = this.value_of(it);
		string[] argv = {};
		foreach (var a in Lex.argv(run)) {
			string[] parts = a.split("{data}");
			for (int i = 0; i < parts.length; i++) parts[i] = Lex.sub(parts[i], "{}", value);
			string word = "";
			if (a != "") word = string.joinv(it.data, parts);
			argv += word;
		}
		if (argv.length == 0) return;
		if (ask == "") {
			this.spawn(argv);
			if (act != "") this.action(act, "menu");
			return;
		}
		var c = new Cmd();
		c.args.add("confirm-run");
		c.kv["text"] = ask + "?";
		c.kv["kind"] = "confirm";
		c.kv["danger"] = "on";
		this.ask(c);
		this.dialog.on_done = (ok) => {
			this.close_dialog();
			if (ok) {
				this.spawn(argv);
				if (act != "") this.action(act, "menu");
			}
			this.focus_view();
		};
	}

	public void spawn(string[] argv) {
		try {
			Pid pid;
			Process.spawn_async(null, argv, child_environment(),
				SpawnFlags.SEARCH_PATH | SpawnFlags.DO_NOT_REAP_CHILD, () => { Posix.setsid(); }, out pid);
			ChildWatch.add(pid, (p, s) => Process.close_pid(p));
		} catch (SpawnError e) {
			this.note(e.message, true);
		}
	}

	public bool runs(Item it) {
		return it.run != "" && this.may_run();
	}

	// only a program of this user may have commands started: not a terminal's
	// inline view, and not after `:: set run=off'
	public bool may_run() {
		return this.get_on("run", true) && this.screen.host.can_run();
	}

	public string menu_for(Item? it) {
		return it != null && it.menu != "" ? it.menu : this.get_str("menu");
	}

	// a click or accept on one item (bar, toolbar, or the cursor)
	public void activate_item(Item it, int button, string key = "enter") {
		bool bar_like = this.layout_name() == "bar" || it.at == "toolbar" || it.at == "footer";
		if (it.show != "" && button == 1) {
			// after this click or key is done with: the view goes off screen
			string name = it.show;
			Idle.add(() => {
				if (!this.closed) this.screen.switch_view(this, name);
				return false;
			});
		} else if (it.run != "" && this.runs(it) && button == 1) {
			if (it.confirm != "") {
				this.confirm_run(it, key);
				return;
			}
			this.run_item(it);
			if (!bar_like) this.finish_accept(key);
			else if (it.at == "footer") this.done_here();
		} else if (bar_like) {
			this.emit(new Event("click").key("view", this.view_name).key("id", it.id)
				.key("button", button.to_string()).value(this.value_of(it)));
		} else {
			this.finish_accept(key);
		}
	}

	private void confirm_run(Item it, string key) {
		var c = new Cmd();
		c.args.add("confirm-run");
		c.kv["text"] = (it.confirm == "on" ? it.text : it.confirm) + "?";
		c.kv["kind"] = "confirm";
		c.kv["danger"] = "on";   // only dangerous actions are confirmed
		this.ask(c);
		this.dialog.on_done = (ok) => {
			this.close_dialog();
			if (ok) {
				this.run_item(it);
				if (it.at == "footer") this.done_here();
				else if (this.layout_name() != "bar") this.finish_accept(key);
			} else {
				this.focus_view();
			}
		};
	}

	private void finish_accept(string key) {
		var values = this.chosen();
		var e = new Event("accept").key("view", this.view_name).key("key", key)
			.key("at", this.cursor_index().to_string());
		if (this.query_text() != "") e.key("query", this.query_text());
		if (values.length == 0) {
			if (this.query_text() == "") return;
			values.add(this.query_text());  // as dmenu: what was typed
		}
		foreach (unowned string v in values.data) e.value(v);
		this.emit(e);
		if (!this.stays() && !this.leave(this.current())) this.done_here();
	}

	public bool leave(Item? it) {
		this.leaving = this.layout != null && this.get_str("closes") != "window" && this.layout.leave(it);
		return this.leaving;
	}

	// this view is finished: it goes, or with `closes=window' all of them
	private void done_here() {
		if (this.get_str("closes") == "window") {
			Idle.add(() => {
				this.screen.host.host_close();
				return false;
			});
		} else if (!this.stays()) {
			this.screen.close_view(this);
		}
	}

	// with `shell=PREFIX', a search text that begins with PREFIX is a command
	// line. Only the user's own programs may set this up (may_run), and it is
	// what was typed, never an item, that the shell is given
	private bool run_typed() {
		string pre = this.get_str("shell");
		string typed = this.entry.text;
		if (pre == "" || !typed.has_prefix(pre) || !this.may_run()) return false;
		string cmd = typed.substring(pre.length).strip();
		if (cmd != "") {
			// a window only if it turns out to need a terminal
			this.spawn({ Runtime.client_path(), "term", "--lazy", "-e", "sh", "-c", cmd });
			this.done_here();
		}
		return true;
	}

	public void accept(string key = "enter") {
		if (this.leaving) return;
		if (key == "enter" && this.run_typed()) return;
		if (this.foot_at >= 0 && this.foot_at < this.foot_items.length) {
			this.activate_item(this.foot_items[this.foot_at], 1, key);
			return;
		}
		var cur = this.current();
		if (cur != null) this.activate_item(cur, 1, key);
		else this.finish_accept(key);
	}

	public void toggle(Item? it = null) {
		var t = it ?? this.current();
		if (t == null || !this.get_on("multi")) return;
		t.marked = !t.marked;
		this.restyle_marks();
	}

	public void move(int delta) {
		int n = (int) this.store.n_items;
		int per_row = this.layout == null ? 1 : this.layout.columns();
		bool step = delta.abs() == 1 || delta.abs() == per_row;
		if (this.foot_at >= 0) {
			int to = this.foot_at + (delta > 0 ? 1 : -1);
			if (to < 0 && n > 0) this.leave_footer();
			else this.enter_footer(to);
			return;
		}
		int now = n == 0 ? 0 : (int) this.sel.selected;
		// past the last row: into the footer
		if (step && delta > 0 && this.foot_cells.length > 0 && (n == 0 || now / per_row == (n - 1) / per_row)) {
			if (delta == per_row) {
				this.enter_footer(0);
				return;
			}
		}
		if (n == 0) return;
		// up from the first row of a search gives the arrows back to the query
		if (this.nav && delta < 0 && step && now < per_row) this.set_nav(false);
		// a grid's last row is as far down as down goes
		if (delta > 1 && now + delta >= n && now / per_row == (n - 1) / per_row) return;
		int p = now + delta;
		if (delta == 1 && p >= n) p = 0;
		else if (delta == -1 && p < 0) p = n - 1;
		p = p.clamp(0, n - 1);
		this.sel.selected = p;
		if (this.layout != null) this.layout.scroll(p);
	}

	// in a layout that knows itself what is beside what
	private bool went(string way) {
		if (this.layout == null || this.foot_at >= 0 || this.store.n_items == 0) return false;
		int to = this.layout.go(way, (int) this.sel.selected);
		if (to == -2) return false;
		if (to >= 0) {
			this.sel.selected = to;
			this.layout.scroll(to);
		} else if (way == "down" && this.foot_cells.length > 0) this.enter_footer(0);
		else if (way == "up" && this.nav) this.set_nav(false);
		return true;
	}

	public void action(string act, string key) {
		var a = act.split(" ", 2);
		string arg = a.length > 1 ? a[1] : "";
		int per_row = this.layout == null ? 1 : this.layout.columns();
		int page = this.layout == null ? 10 : this.layout.page();
		switch (a[0]) {
		case "accept": this.accept(key); break;
		case "abort":
			if (this.get_str("back") != "" && this.query_text() == "")
				this.screen.switch_view(this, this.get_str("back"));
			else this.screen.abort(this);
			break;
		case "up": case "down": case "first": case "last": case "page-up": case "page-down":
			if (this.went(a[0])) break;
			int all = (int) this.store.n_items;
			int by = a[0].has_prefix("page-") ? page : a[0] == "first" || a[0] == "last" ? all : per_row;
			this.move(a[0] == "first" || a[0].has_suffix("up") ? -by : by);
			break;
		case "toggle":
			this.toggle();
			if (!this.went("right")) this.move(1);
			break;
		case "toggle-all": case "select-all":
			if (!this.get_on("multi")) break;
			bool any = a[0] == "select-all";
			for (uint i = 0; i < this.store.n_items; i++) if (!((Item) this.store.get_item(i)).marked) any = true;
			for (uint i = 0; i < this.store.n_items; i++) ((Item) this.store.get_item(i)).marked = any;
			this.restyle_marks();
			break;
		case "toggle-up": case "toggle-down":
			this.toggle();
			this.move(a[0] == "toggle-up" ? -1 : 1);
			break;
		case "clear-selection": this.clear_marks(); break;
		case "search": this.open_search(""); break;
		case "toggle-search":
			if (this.search_open || this.editing_path) this.close_search();
			else this.open_search("");
			break;
		case "edit-path": this.edit_path(); break;
		case "context-menu":
			if (this.menu_for(this.current()) != "") this.popup(this.menu_for(this.current()));
			break;
		case "remove-item": {
			var gone = this.current();
			if (gone == null) break;
			this.items.remove(gone);
			if (gone.id != "") this.by_id.remove(gone.id);
			this.full = true;
			this.refresh_soon();
			break;
		}
		case "sort": {
			// `COL:desc' starts with the last; again turns it round
			bool desc = arg.has_suffix(":desc");
			string by = desc ? arg.substring(0, arg.length - 5) : arg;
			this.sort_by(by, (this.get_str("sort", "none") == arg) != desc);
			break;
		}
		case "sort-reverse": {
			string now = this.get_str("sort", "none");
			if (now == "none") now = "text";
			bool was = now.has_suffix(":desc");
			this.sort_by(was ? now.substring(0, now.length - 5) : now, !was);
			break;
		}
		case "clear-query": this.entry.text = ""; break;
		case "preview-up": if (this.preview != null) this.preview.scroll(-1); break;
		case "preview-down": if (this.preview != null) this.preview.scroll(1); break;
		case "toggle-preview": this.toggle_preview(); break;
		case "toggle-side":
			// no list of places of its own: the window's second pane
			if (this.side == null || this.side.lines == 0) {
				this.screen.toggle_drawer();
				break;
			}
			if (this.narrow) {
				// over the items until something is chosen in it
				if (this.side != null && this.side.lines > 0) this.drawer.visible = !this.drawer.visible;
				break;
			}
			this.side_hidden = !this.side_hidden;
			this.remember("side", this.side_hidden ? "off" : "on");
			this.show_side();
			break;
		case "layout-list": case "layout-grid": case "layout-mosaic": case "layout-table":
			this.set_layout(a[0].substring(7));
			break;
		case "toggle-layout":
			this.set_layout(this.layout_name() == "grid" ? "table" : "grid");
			break;
		case "zoom-in": case "zoom-out":
			if (this.layout != null && this.layout.zoom(a[0] == "zoom-in" ? 1 : -1)) break;
			int z = (int) (this.icon_size() * (a[0] == "zoom-in" ? 1.25 : 0.8));
			this.remember("zoom-" + this.layout_name(), z.clamp(12, 256).to_string());
			this.rebuild = true;
			this.refresh_soon();
			break;
		case "zoom-reset":
			this.remember("zoom-" + this.layout_name(), "0");
			this.rebuild = true;
			this.refresh_soon();
			break;
		case "popup": this.popup(arg); break;
		case "emit": this.emit_name(arg, key); break;
		default:
			this.screen.report_error("unknown action " + a[0]);
			break;
		}
	}

	public void bind_key(string key, string act) {
		if (act == "") this.binds.remove(key);
		else this.binds[key] = act;
	}

	public bool press(string key) {
		var act = this.binds[key];
		if (act == null) return false;
		this.action(act, key);
		return true;
	}

	// `ntrm key': what the key would do here, if anything
	public bool press_from_outside(string key) {
		if (this.dialog != null) return this.dialog.key(key);
		if (this.menu != null) {
			if (key != "esc") return false;
			this.menu.popdown();
			return true;
		}
		// the program of a terminal view is not ours to type to
		return this.layout_name() != "term" && this.press(key);
	}

	private bool on_key(uint val, Gdk.ModifierType state) {
		string key = Keys.name(val, state);
		this.by_pointer = false;
		if (this.dialog != null) return this.dialog.key(key);
		if (this.menu != null) {
			if (key != "esc") return false;
			this.menu.popdown();
			return true;
		}
		if (this.layout_name() == "term") return false;
		if (val == Gdk.Key.Alt_L || val == Gdk.Key.Alt_R) this.show_mnemonics(true);
		if (key == "esc" && this.screen.close_drawer()) return true;
		if (this.drawer.visible && key == "esc") {
			this.close_drawer();
			return true;
		}
		bool paths = this.get_str("path") != "";
		if (this.editing_path) {
			if (key == "esc") this.close_search();
			else if (key == "enter") {
				string to = this.entry.text;
				this.close_search();
				this.emit(new Event("go").key("view", this.view_name).key("from", "edit").value(to));
			} else return false;
			return true;
		}
		// with a path bar, Esc first leaves the search or the selection
		if (paths && key == "esc") {
			if (this.search_open || this.entry.text != "") {
				this.close_search();
				return true;
			}
			foreach (unowned Item it in this.items.data) {
				if (it.marked) {
					this.clear_marks();
					return true;
				}
			}
		}
		// text editing keys stay with a search box that has text. Del goes
		// to the items when there is nothing after the caret to delete
		bool typing = this.entry.visible && this.entry.text != "" && !this.nav;
		// after moving among the results, left and right stay with them
		if (this.entry.visible && this.entry.text != "" &&
		    (key == "up" || key == "down" || key == "page-up" || key == "page-down" || key == "tab" || key == "ctrl-n" || key == "ctrl-p"))
			Idle.add(() => {
				if (!this.closed) this.set_nav(true);
				return false;
			});
		// across the panes of a split, and into a footer's menu
		if (this.layout_name() == "list" && !typing && !this.binds.contains(key)) {
			if (this.foot_at >= 0 && key == "right" && this.foot_items[this.foot_at].menu != "") {
				this.popup_at(this.foot_items[this.foot_at].menu, this.foot_cells[this.foot_at].get_last_child());
				return true;
			}
			if ((key == "left" || key == "right") && this.screen.focus_neighbour(this, key == "right")) return true;
		}
		if (typing && (key == "left" || key == "right" || key == "home" || key == "end" ||
		               key == "del" && this.entry_wants_delete() ||
		               key == "ctrl-a" || key == "ctrl-v" ||
		               (key == "ctrl-c" || key == "ctrl-x") && this.entry_has_selection())) return false;
		if ((this.layout_name() == "grid" || this.layout_name() == "mosaic") && !typing && (key == "left" || key == "right")) {
			if (!this.went(key)) this.move(key == "left" ? -1 : 1);
			return true;
		}
		if (this.layout_name() == "image" && (key == "left" || key == "right")) {
			this.move(key == "left" ? -1 : 1);
			return true;
		}
		if (!typing && (key == "home" || key == "end") && !this.binds.contains(key)) {
			this.action(key == "home" ? "first" : "last", key);
			return true;
		}
		if (key == "tab" && !this.get_on("multi") && this.binds["tab"] == "toggle") {
			this.move(1);
			return true;
		}
		// ctrl-c copies the search text if some of it is selected
		int s, e;
		if (key == "ctrl-c" && this.entry.visible && this.entry.get_selection_bounds(out s, out e)) return false;
		if (this.press(key)) return true;
		// a binding comes first; then the toolbar's Alt+letter
		var button = this.alt_items[key];
		if (button != null) {
			this.activate_item(button, 1);
			return true;
		}
		// typing anywhere starts a search when the path bar is shown
		unichar u = Gdk.keyval_to_unicode(val);
		// a pane without a search box hands typing to one that has it
		if (this.get_str("type-to") != "" && u > 32 && u != 127 &&
		    (state & (Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.ALT_MASK)) == 0) {
			this.screen.type_in(this.get_str("type-to"), u.to_string());
			return true;
		}
		bool away = this.entry.visible && this.entry.get_focus_child() == null;
		if ((paths && !this.entry.visible || away) && this.searching && u > 32 && u != 127 &&
		    (state & (Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.ALT_MASK)) == 0) {
			this.open_search(u.to_string());
			return true;
		}
		return false;
	}
}

// Key names as fzf writes them
namespace Keys {
	public string name(uint val, Gdk.ModifierType state) {
		string k;
		bool shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
		switch (val) {
		case Gdk.Key.Return: case Gdk.Key.KP_Enter: k = "enter"; break;
		case Gdk.Key.Escape: k = "esc"; break;
		case Gdk.Key.Tab: k = "tab"; break;
		case Gdk.Key.ISO_Left_Tab: k = "tab"; shift = true; break;
		case Gdk.Key.Up: k = "up"; break;
		case Gdk.Key.Down: k = "down"; break;
		case Gdk.Key.Left: k = "left"; break;
		case Gdk.Key.Right: k = "right"; break;
		case Gdk.Key.Home: k = "home"; break;
		case Gdk.Key.End: k = "end"; break;
		case Gdk.Key.Page_Up: k = "page-up"; break;
		case Gdk.Key.Page_Down: k = "page-down"; break;
		case Gdk.Key.Delete: k = "del"; break;
		case Gdk.Key.BackSpace: k = "backspace"; break;
		case Gdk.Key.Menu: k = "menu"; break;
		case Gdk.Key.space: k = "space"; break;
		case Gdk.Key.plus: k = "plus"; shift = false; break;
		case Gdk.Key.minus: k = "minus"; break;
		case Gdk.Key.equal: k = "equal"; break;
		default:
			if (val >= Gdk.Key.F1 && val <= Gdk.Key.F12) {
				k = "f%u".printf(val - Gdk.Key.F1 + 1);
				break;
			}
			unichar u = (unichar) Gdk.keyval_to_unicode(Gdk.keyval_to_lower(val));
			if (u == 0) return "";
			k = u.to_string();
			// plain typing is not a binding
			if ((state & (Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.ALT_MASK)) == 0) return k;
			shift = false;
			break;
		}
		if (shift) k = "shift-" + k;
		if ((state & Gdk.ModifierType.ALT_MASK) != 0) k = "alt-" + k;
		if ((state & Gdk.ModifierType.CONTROL_MASK) != 0) k = "ctrl-" + k;
		return k;
	}
}
