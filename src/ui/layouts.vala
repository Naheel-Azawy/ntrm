// The content of a view: list, grid, table, bar, text, image, terminal, web.

class Layout : Object {
	public unowned View view;
	public Gtk.Widget widget;

	public static Layout create(View v) {
		switch (v.layout_name()) {
		case "grid":  return new ListLayout(v, true);
		case "mosaic": return new MosaicLayout(v);
		case "table": return new TableLayout(v);
		case "bar":   return new BarLayout(v);
		case "text":  return new TextLayout(v);
		case "image": return new ImageLayout(v);
		case "term":  return new TermLayout(v);
		case "web":   return new WebLayout(v);
		default:      return new ListLayout(v, false);
		}
	}

	public virtual void update() {}
	public virtual void clear() {}
	public virtual void stop() {}
	public virtual bool wants_items() { return false; }
	public virtual void scroll(uint pos) {}
	public virtual void resized(int width) {}

	// the width that holds the items without spare room; 0: no opinion
	public virtual int fit_width() { return 0; }
	public virtual int columns() { return 1; }
	public virtual int page() { return 10; }
	public virtual bool zoom(int d) { return false; }
	public virtual Gtk.Widget? cursor_widget() { return null; }
	// show how the view ends, with the item picked if any, then close it; or don't
	public virtual bool leave(Item? it) { return false; }
	// the pointer was put on the item under the cursor
	public virtual void pointed() {}
	// what it shows is on its way to its place
	public virtual bool moving() { return false; }

	// Where a layout without even rows goes from an item: see Mosaic.go().
	// -2: the order of the list and columns() tell
	public virtual int go(string way, int pos) { return -2; }

	// icons of the rows on screen are loaded first
	protected void icons_first(Gtk.ScrolledWindow sw) {
		this.view.screen.icons.reprioritize(sw);
	}
}

// A row or cell: icon and name, a dimmer second line
class RowBox : Gtk.Box {
	public Item? tipped = null;   // whose tooltip it last was
	public IconPic? img = null;
	public Gtk.Label lbl;
	public Gtk.Label? sub = null;
	public Item? item = null;
	public bool handle = false;   // its icon and name drag
	public unowned Gtk.ListItem? li = null;   // of a list of GTK
	public uint at = 0;           // else: its place in the list
	public signal void beside(double x, double y);   // a right click next to it, in its cell
	private string text = "";
	private bool ansi = false;
	private bool plain = false;   // its colors are left out
	private Gdk.RGBA ink = {};    // the color matches are tinted for
	private bool searched = false;
	private Pango.AttrList? look = null;   // the colors of its text
	private unowned View? view = null;   // whose query it is matched with

	public uint position() { return this.li != null ? this.li.position : this.at; }

	// (owned: it may be this.text itself, which the assignment would free)
	public void say(owned string text, bool ansi, bool selected) {
		this.text = text;
		this.ansi = ansi;
		this.plain = selected && Theme.now().plain_selected;
		string shown;
		this.look = null;
		try {
			Pango.parse_markup(item_markup(this.item, text, ansi, "", 0, this.plain), -1, 0, out this.look, out shown, null);
		} catch (Error e) {
			shown = printable(text);
		}
		this.lbl.set_text(shown);
		this.highlight(true);
	}

	// `view' is null where the text is not what is searched
	public void match_with(View? view) {
		this.view = view;
		this.highlight();
	}

	// marks what the query found in the text
	public void highlight(bool fresh = false) {
		int[] spans = {};
		if (this.view != null && this.item != null) spans = this.view.found_in(this.lbl.get_text());
		if (spans.length == 0 && !this.searched && !fresh) return;
		this.searched = spans.length > 0;
		// the color it has, whatever style sheet that is from
		this.ink = this.get_color();
		tint_spans(this.lbl, spans, this.ink, this.look);
	}

	// under the cursor it has another
	public override void css_changed(Gtk.CssStyleChange change) {
		base.css_changed(change);
		if (this.searched && !this.ink.equal(this.get_color())) this.highlight();
	}

	// under another theme
	public void repaint() {
		var cell = this.get_parent();
		if (this.item != null && this.text != "")
			this.say(this.text, this.ansi, cell != null && (cell.get_state_flags() & Gtk.StateFlags.SELECTED) != 0);
	}

	// colors that read well on the list may not on what marks the cursor
	public void picked(bool selected) {
		bool p = selected && Theme.now().plain_selected;
		if (p != this.plain && this.item != null && this.text != "") this.say(this.text, this.ansi, selected);
	}

	// is (x, y) of `from' on the icon or on the letters of the name
	public bool grips(Gtk.Widget from, double x, double y) {
		if (!this.handle) return false;
		Graphene.Point p = {}, q = { (float) x, (float) y };
		if (this.img != null && this.img.visible && from.compute_point(this.img, q, out p) && this.img.contains(p.x, p.y))
			return true;
		if (!from.compute_point(this.lbl, q, out p)) return false;
		int ox, oy;
		this.lbl.get_layout_offsets(out ox, out oy);
		Pango.Rectangle r;
		this.lbl.get_layout().get_pixel_extents(null, out r);
		return p.x >= ox + r.x - 2 && p.x <= ox + r.x + r.width + 2 && p.y >= oy + r.y && p.y <= oy + r.y + r.height;
	}
}

// What rows of all layouts share: pointer, tooltips, drag, icons
class Rows : Object {
	public unowned View view;

	public Rows(View v) {
		this.view = v;
	}

	public void attach(RowBox row, Gtk.ListItem? li = null) {
		row.li = li;
		var click = new Gtk.GestureClick();
		var with_key = Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK;
		Gdk.ModifierType late = 0;
		click.button = 0;
		click.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		click.pressed.connect((n, x, y) => {
			uint b = click.get_current_button();
			var state = click.get_current_event_state();
			bool multi = this.view.get_on("multi");
			late = 0;
			if (b == 1 && (state & with_key) != 0 && multi) {
				// on what can be dragged it may be a drag with the key held:
				// then it marks only when released in place
				if (this.view.is_files() && row.handle && row.grips(row, x, y)) {
					late = state & with_key;
					return;
				}
				this.mark(row, state);
				click.set_state(Gtk.EventSequenceState.CLAIMED);
			} else if (b == 1) {
				if (multi && row.item != null && !row.item.marked) this.view.clear_marks();
			} else if (b == 2 || b == 3) {
				if (this.other_button(row, b, x, y)) click.set_state(Gtk.EventSequenceState.CLAIMED);
			}
		});
		row.add_controller(click);
		Tips.on_move(row, () => {
			if (row.item != null) this.view.point_at(row.position());
		});
		if (li != null) li.notify["selected"].connect(() => row.picked(li.selected));
		add_long_press(row, (x, y) => this.other_button(row, 3, x, y));
		row.beside.connect((x, y) => this.other_button(row, 3, x, y));
		double down_x = 0, down_y = 0;
		click.pressed.connect((n, x, y) => { down_x = x; down_y = y; });
		click.released.connect((n, x, y) => {
			if (late != 0) {
				// the list would take the same click for itself
				click.set_state(Gtk.EventSequenceState.CLAIMED);
				if (row.contains(x, y)) this.mark(row, late);
				late = 0;
				return;
			}
			if (n != 1 || click.get_current_button() != 1 || !this.one_click()) return;
			if ((click.get_current_event_state() &
			     (Gdk.ModifierType.CONTROL_MASK | Gdk.ModifierType.SHIFT_MASK)) != 0) return;
			// a release elsewhere is a change of mind
			if (!row.contains(x, y) || Math.fabs(x - down_x) > 16 || Math.fabs(y - down_y) > 16) return;
			this.view.sel.selected = row.position();
			this.view.accept("mouse-1");
		});

		row.map.connect(() => Tips.fresh(row));
		row.has_tooltip = true;
		row.query_tooltip.connect((x, y, kb, tt) => {
			var it = row.item;
			if (it == null || this.view.menu_open() || (!kb && !Tips.ready(row))) return false;
			// (no nested ?: with temporaries: valac frees them too early)
			string t = it.tip;
			if (t == "" && this.view.is_files()) t = it.file_tooltip(this.view.full_path(it));
			if (t == "") return false;
			// the line breaks stay, other control characters are shown
			var shown = new StringBuilder();
			foreach (unowned string l in t.split("\n")) {
				if (shown.len > 0) shown.append_c('\n');
				shown.append(printable(l));
			}
			tt.set_text(shown.str);
			Tips.showing(row);
			return true;
		});

		// only the icon and the name drag: the rest of a row is free for
		// selecting by dragging
		if (this.view.is_files() && row.handle) this.drag_source(row);
	}

	// a click with Ctrl or Shift
	private void mark(RowBox row, Gdk.ModifierType state) {
		if (row.item == null) return;
		if ((state & Gdk.ModifierType.CONTROL_MASK) == 0) {
			this.view.mark_range(row.position());
			return;
		}
		// the item under the cursor is part of what is selected
		var cur = this.view.current();
		bool any = false;
		foreach (unowned Item it in this.view.items.data) if (it.marked) any = true;
		if (!any && cur != null && cur != row.item) cur.marked = true;
		this.view.toggle(row.item);
		this.view.sel.selected = row.position();
	}

	// the middle or right button on a row (or a long press): a binding, else
	// its menu. True if either took it
	private bool other_button(RowBox row, uint b, double x, double y) {
		if (row.item == null) return false;
		if (!row.item.marked) this.view.clear_marks();
		this.view.sel.selected = row.position();
		if (this.view.press("mouse-%u".printf(b))) return true;
		string menu = b == 3 ? this.view.menu_for(row.item) : "";
		if (menu == "") return false;
		this.view.popup_point(menu, row, x, y);
		return true;
	}

	public bool one_click() { return this.view.one_click(); }

	private void drag_source(RowBox row) {
		var ds = new Gtk.DragSource();
		ds.actions = DROPS;
#if LAYER_SHELL
		unowned Frame? frame = null;
		ds.drag_begin.connect((d) => {
			frame = row.get_root() as Frame;
			if (frame != null) frame.dragging(true);
		});
		ds.drag_end.connect((d, del) => {
			if (frame != null) frame.dragging(false);
		});
#endif
		ds.prepare.connect((x, y) => {
			if (row.item == null || !row.grips(row, x, y)) return null;
			File[] files = {};
			if (row.item.marked) {
				foreach (unowned Item it in this.view.items.data) if (it.marked) files += File.new_for_path(this.view.full_path(it));
			} else {
				files += File.new_for_path(this.view.full_path(row.item));
			}
			var v = Value(typeof(Gdk.FileList));
			v.set_boxed(new Gdk.FileList.from_array(files));
			return new Gdk.ContentProvider.for_value(v);
		});
		row.add_controller(ds);
	}

	public void bind(RowBox row, Item it, bool selected) {
		row.item = it;
		if (row.tipped != it) Tips.fresh(row);
		row.tipped = it;
		// a hand where one click opens; the arrow where it only selects
		row.set_cursor_from_name(this.one_click() ? "pointer" : null);
		bool ansi = this.view.ansi();
		row.say(it.shown(this.view.field("label")), ansi, selected);
		row.match_with(this.view);
		if (it.klass != "" && Lex.valid_id(it.klass)) row.add_css_class(it.klass);
		if (it.marked) row.add_css_class("marked");
		if (row.sub != null) {
			row.sub.visible = it.sub != "";
			row.sub.label = printable(it.sub);
		}
		// (one that fills its room asks when it knows how much that is)
		if (row.img != null && !row.img.fill) {
			row.img.clear();
			this.load_icon(row, it, this.view.icon_size());
		}
	}

	public void load_icon(RowBox row, Item it, int size) {
		uint gen = IconLoader.bump_gen(row.img);
		row.img.pixel_size = size;
		var icons = this.view.screen.icons;
		if (it.icon != "") icons.request(row.img, it.icon, size, false, gen);
		else if (this.view.is_files()) icons.request_file(row.img, this.view.full_path(it), size, gen,
			this.view.get_on("thumbs") && this.view.screen.host.can_run());
	}

	public void unbind(RowBox row) {
		if (row.item != null && row.item.klass != "") row.remove_css_class(row.item.klass);
		row.remove_css_class("marked");
		row.item = null;
	}

	public void drop_target(Gtk.Widget w) {
		Drops.accept(w, this.view, (x, y) => {
			for (var at = w.pick(x, y, Gtk.PickFlags.DEFAULT); at != null && at != w; at = at.get_parent()) {
				var r = at as RowBox ?? at.get_first_child() as RowBox;
				if (r != null && r.item != null && r.item.is_dir(this.view.full_path(r.item)))
					return this.view.full_path(r.item);
			}
			return this.view.base_dir();
		});
	}
}

// Sets the number of columns from the width the grid is being given, before the
// grid is allocated: no frame has more columns than fit.
class FitBin : Gtk.Widget {
	private Gtk.Widget child;
	private unowned ListLayout owner;

	public FitBin(ListLayout owner, Gtk.Widget child) {
		this.owner = owner;
		this.child = child;
		child.set_parent(this);
	}

	public override void measure(Gtk.Orientation o, int for_size, out int min, out int nat,
	                             out int min_base, out int nat_base) {
		this.child.measure(o, for_size, out min, out nat, null, null);
		min_base = nat_base = -1;
	}

	public override void size_allocate(int width, int height, int baseline) {
		if (this.owner != null) this.owner.fit_allocation(width);
		this.child.allocate(width, height, baseline, null);
	}

	public override void dispose() {
		if (this.child != null) this.child.unparent();
		this.child = null;
		base.dispose();
	}
}

class ListLayout : Layout {
	private bool grid;
	private Rows rows;
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();
	private Gtk.ListView? list = null;
	private Gtk.GridView? gv = null;
	private int cell_w;
	private int cols = 1;
	private int fit_w = 0;
	private int fit_cell = 0;

	public ListLayout(View v, bool grid) {
		this.view = v;
		this.grid = grid;
		this.rows = new Rows(v);
		this.cell_w = int.max(v.icon_size() + 24, 104);
		var f = new Gtk.SignalListItemFactory();
		f.setup.connect((o) => this.setup((Gtk.ListItem) o));
		f.bind.connect((o) => {
			var li = (Gtk.ListItem) o;
			this.rows.bind((RowBox) li.child, (Item) li.item, li.selected);
		});
		f.unbind.connect((o) => this.rows.unbind((RowBox) ((Gtk.ListItem) o).child));
		bool single = !v.is_files() && !v.get_on("multi");
		if (grid) {
			this.gv = new Gtk.GridView(v.sel, f);
			int fixed = int.parse(v.get_str("grid-columns", "0")).clamp(0, 32);
			this.gv.max_columns = fixed > 0 ? fixed : 1;
			if (fixed > 0) {
				this.gv.min_columns = fixed;
				this.cols = fixed;
			}
			this.gv.activate.connect((pos) => { if (!single) this.activated(pos); });
			this.gv.add_css_class("itemview");
			this.sw.child = this.gv;
		} else {
			this.list = new Gtk.ListView(v.sel, f);
			this.list.activate.connect((pos) => { if (!single) this.activated(pos); });
			this.list.add_css_class("itemview");
			this.sw.child = this.list;
		}
		this.sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
		this.sw.vexpand = true;
		this.sw.hexpand = true;
		this.sw.propagate_natural_height = true;
		this.widget = grid ? (Gtk.Widget) new FitBin(this, this.sw) : this.sw;
		this.rows.drop_target(this.sw);
		if (grid) {
			// the number of columns follows the width; the columns in use must
			// not set the least width, or the window could not shrink
			this.sw.hscrollbar_policy = Gtk.PolicyType.EXTERNAL;
		}
		this.sw.vadjustment.value_changed.connect(() => this.icons_first(this.sw));
	}

	public override void update() { this.icons_first(this.sw); }

	// `grid-columns' fixes the number, `max-columns' limits it
	private int wanted_columns(int w, int cell) {
		int fixed = int.parse(this.view.get_str("grid-columns", "0"));
		int most = int.parse(this.view.get_str("max-columns", "0"));
		if (fixed > 0) return fixed.clamp(1, 32);
		int n = int.max(1, w / (cell + 6));
		return most > 0 ? int.min(n, most) : n;
	}

	private void apply_columns(int n) {
		this.cols = n;
		// the least must never pass the most on the way
		if (n > this.gv.max_columns) this.gv.max_columns = n;
		this.gv.min_columns = n;
		this.gv.max_columns = n;
	}

	internal void fit_allocation(int w) {
		if (w <= 0) return;
		// a scrollbar that is not an overlay takes its own room
		unowned Gtk.Widget bar = this.sw.get_vscrollbar();
		if (!this.sw.overlay_scrolling && bar.get_child_visible()) w -= bar.get_width();
		int cell = this.cell_width();
		if (w != this.fit_w || cell != this.fit_cell) {
			this.fit_w = w;
			this.fit_cell = cell;
			int n = this.wanted_columns(w, cell);
			if (n != this.cols || n != (int) this.gv.min_columns) this.apply_columns(n);
		}
		// cells wider than estimated (a large font): take columns away
		while (this.cols > 1) {
			// one cell tells: measuring all of them is half the work of a layout
			int min;
			var cell_w = this.gv.get_first_child();
			if (cell_w == null) break;
			cell_w.measure(Gtk.Orientation.HORIZONTAL, -1, out min, null, null, null);
			if (min * this.cols + 16 <= w) break;
			this.apply_columns(this.cols - 1);
		}
	}

	// a label beside its icon takes its own width
	private int cell_width() {
		if (this.view.get_str("label-at") != "right") return this.cell_w;
		int text = 0;
		for (int i = 0; i < int.min(this.view.items.length, 100); i++) {
			int tw, th;
			this.view.create_pango_layout(printable(this.view.items[i].text)).get_pixel_size(out tw, out th);
			text = int.max(text, tw);
		}
		return this.view.icon_size() + int.min(text, 260) + 44;
	}

	public override int fit_width() {
		if (!this.grid) return 0;
		int most = int.parse(this.view.get_str("max-columns", "6"));
		int n = this.wanted_columns(int.MAX / 2, this.cell_width());
		int fixed = int.parse(this.view.get_str("grid-columns", "0"));
		if (fixed <= 0) n = int.min(n, int.min(most > 0 ? most : 6, int.max(1, this.view.items.length)));
		// cells, their gaps, and the margins around them
		return n * (this.cell_width() + 6) + 16;
	}

	public override void resized(int width) {
		// only to measure a window not shown yet; fit_allocation() decides after
		if (this.grid && this.fit_w == 0 && width > 2) {
			int n = this.wanted_columns(width - 2, this.cell_width());
			if (n != this.cols) this.apply_columns(n);
		}
	}

	private void setup(Gtk.ListItem li) {
		var v = this.view;
		var row = new RowBox();
		row.handle = true;
		bool tall = this.grid && v.get_str("label-at") != "right";
		row.orientation = tall ? Gtk.Orientation.VERTICAL : Gtk.Orientation.HORIZONTAL;
		row.spacing = tall ? 4 : 10;
		row.add_css_class("itemrow");
		row.img = new IconPic();
		int size = v.icon_size();
		row.img.pixel_size = size;
		// icons take room only where items have them
		bool icons = v.is_files() || this.has_icons();
		row.img.visible = icons;
		if (tall) row.img.halign = Gtk.Align.CENTER;
		row.lbl = new Gtk.Label("");
		row.lbl.ellipsize = Pango.EllipsizeMode.END;
		row.sub = new Gtk.Label("");
		row.sub.add_css_class("sub");
		row.sub.ellipsize = Pango.EllipsizeMode.END;
		row.sub.visible = false;
		row.append(row.img);
		if (tall) {
			row.width_request = this.cell_w;
			int chars = int.parse(v.get_str("label-width", "0")).clamp(0, 200);
			row.lbl.max_width_chars = chars > 0 ? chars : 12;
			row.lbl.wrap = true;
			row.lbl.wrap_mode = Pango.WrapMode.WORD_CHAR;
			row.lbl.lines = 2;
			row.lbl.justify = Gtk.Justification.CENTER;
			row.sub.max_width_chars = row.lbl.max_width_chars;
			row.append(row.lbl);
			row.append(row.sub);
		} else {
			var t = vbox();
			t.add_css_class("itemtext");
			t.valign = Gtk.Align.CENTER;
			if (this.grid) row.add_css_class("beside");
			t.hexpand = true;
			row.lbl.xalign = 0;
			row.sub.xalign = 0;
			int chars = int.parse(v.get_str("label-width", "0")).clamp(0, 200);
			if (chars > 0) row.lbl.max_width_chars = row.sub.max_width_chars = chars;
			t.append(row.lbl);
			t.append(row.sub);
			row.append(t);
		}
		this.rows.attach(row, li);
		li.child = row;
		li.focusable = false;
	}

	private bool has_icons() {
		unowned View v = this.view;
		for (int i = 0; i < int.min(v.items.length, 200); i++) if (v.items[i].icon != "") return true;
		return false;
	}

	private void activated(uint pos) {
		this.view.sel.selected = pos;
		this.view.accept("mouse-1");
	}

	public override void scroll(uint pos) {
		if (pos >= this.view.store.n_items) return;
		if (this.grid) this.gv.scroll_to(pos, Gtk.ListScrollFlags.NONE, null);
		else this.list.scroll_to(pos, Gtk.ListScrollFlags.NONE, null);
	}

	public override int columns() { return this.grid ? this.cols : 1; }
	public override int page() {
		int rows = int.max(1, this.sw.get_height() / (this.grid ? this.view.icon_size() + 40 : 30));
		return rows * this.columns();
	}

	public override Gtk.Widget? cursor_widget() {
		var cur = this.view.current();
		Gtk.Widget w = this.grid ? (Gtk.Widget) this.gv : (Gtk.Widget) this.list;
		for (var c = w.get_first_child(); c != null; c = c.get_next_sibling()) {
			var r = c.get_first_child() as RowBox;
			if (r != null && r.item == cur) return r;
		}
		return null;
	}
}

class TableLayout : Layout {
	private Rows rows;
	private Gtk.ColumnView cv;
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();

	public TableLayout(View v) {
		this.view = v;
		this.rows = new Rows(v);
		this.cv = new Gtk.ColumnView(v.sel);
		this.cv.add_css_class("itemview");
		this.cv.activate.connect((pos) => {
			v.sel.selected = pos;
			v.accept("mouse-1");
		});
		string[] specs = Lex.argv(v.get_str("columns"));
		if (specs.length == 0) specs = { "Name:0" };
		int n = 0;
		foreach (var spec in specs) if (spec != "") this.column(spec.split(":"), n++);
		this.show_sort();
		var sorter = (Gtk.ColumnViewSorter) this.cv.get_sorter();
		sorter.changed.connect(() => {
			var col = sorter.primary_sort_column;
			if (this.showing || col == null) return;
			this.view.sort_by(col.title, sorter.primary_sort_order == Gtk.SortType.DESCENDING);
		});
		this.sw.child = this.cv;
		this.sw.vexpand = true;
		this.sw.hexpand = true;
		this.sw.propagate_natural_height = true;
		this.widget = this.sw;
		this.rows.drop_target(this.sw);
		this.sw.vadjustment.value_changed.connect(() => this.icons_first(this.sw));
	}

	private bool showing = false;

	// a narrow view drops columns from the end; the first always stays
	public override void resized(int width) {
		var cols = this.cv.columns;
		int left = width - 220;
		for (uint i = 1; i < cols.get_n_items(); i++) {
			var c = (Gtk.ColumnViewColumn) cols.get_item(i);
			left -= c.fixed_width > 0 ? c.fixed_width : 120;
			c.visible = left >= 0;
		}
	}

	// the arrow in the header of the column sorted by
	private void show_sort() {
		string by = this.view.get_str("sort", "none");
		bool desc = by.has_suffix(":desc");
		if (desc) by = by.substring(0, by.length - 5);
		var cols = this.cv.columns;
		for (uint i = 0; i < cols.get_n_items(); i++) {
			var c = (Gtk.ColumnViewColumn) cols.get_item(i);
			if (c.title != by) continue;
			var sorter = (Gtk.ColumnViewSorter) this.cv.get_sorter();
			// GTK keeps arrows on the columns chosen before: one is enough
			if (sorter.get_n_sort_columns() < 2 && sorter.primary_sort_column == c && (sorter.primary_sort_order == Gtk.SortType.DESCENDING) == desc) return;
			this.showing = true;
			this.cv.sort_by_column(null, Gtk.SortType.ASCENDING);
			this.cv.sort_by_column(c, desc ? Gtk.SortType.DESCENDING : Gtk.SortType.ASCENDING);
			this.showing = false;
			return;
		}
		var was = (Gtk.ColumnViewSorter) this.cv.get_sorter();
		if (was.primary_sort_column == null) return;
		this.showing = true;
		this.cv.sort_by_column(null, Gtk.SortType.ASCENDING);
		this.showing = false;
	}

	public override void update() {
		this.show_sort();
		this.icons_first(this.sw);
	}

	private void column(string[] p, int index) {
		string title = p[0];
		string field = p.length > 1 ? p[1] : "0";
		bool num = false;
		int width = 0;
		for (int i = 2; i < p.length; i++) {
			if (p[i] == "num") num = true;
			else width = int.parse(p[i]).clamp(0, 4000);
		}
		var f = new Gtk.SignalListItemFactory();
		bool first = index == 0;
		f.setup.connect((o) => {
			var li = (Gtk.ListItem) o;
			var row = new RowBox();
			row.handle = first;
			row.spacing = 6;
			row.add_css_class("cell");
			if (first && this.view.is_files()) {
				row.img = new IconPic();
				row.img.pixel_size = this.view.icon_size();
				row.append(row.img);
			}
			row.lbl = new Gtk.Label("");
			row.lbl.ellipsize = Pango.EllipsizeMode.END;
			row.lbl.xalign = num ? 1 : 0;
			row.lbl.hexpand = true;
			row.append(row.lbl);
			this.rows.attach(row, li);
			li.child = row;
		});
		f.bind.connect((o) => {
			var li = (Gtk.ListItem) o;
			var row = (RowBox) li.child;
			var it = (Item) li.item;
			this.rows.bind(row, it, li.selected);
			int k = int.parse(field);
			if (field.has_prefix("@")) {
				row.match_with(null);
				row.say("", false, false);
				row.lbl.set_text(it.attr(this.view.full_path(it), field));
			} else if (k > 0) {
				row.match_with(k == this.view.field("label") ? this.view : null);
				row.say(it.shown(k), this.view.ansi(), li.selected);
			}
		});
		f.unbind.connect((o) => this.rows.unbind((RowBox) ((Gtk.ListItem) o).child));
		var c = new Gtk.ColumnViewColumn(title, f);
		c.resizable = true;
		// only to make the header a button: the view orders the items
		c.sorter = new Gtk.CustomSorter(null);
		if (width > 0) c.fixed_width = width;
		else c.expand = first;
		this.cv.append_column(c);
	}

	public override void scroll(uint pos) {
		if (pos < this.view.store.n_items) this.cv.scroll_to(pos, null, Gtk.ListScrollFlags.NONE, null);
	}
	public override int page() { return int.max(1, this.sw.get_height() / 30); }
}

// Items side by side in three regions; an item with a known id is redrawn
// in place.
// One item of a bar, kept for as long as its id is there: a new line for the
// id changes what it shows, not the widget under the pointer
class BarCell : Object {
	public Gtk.Box box = hbox(4);
	public Item? item = null;
	private IconPic img = new IconPic();
	private Gtk.Label lbl = new Gtk.Label(null);
	private string icon = "";

	public BarCell(View v) {
		this.box.add_css_class("bar-item");
		// with `gap=' the writer spaces things, also an icon from its text
		if (v.get_str("gap") != "") this.box.spacing = 0;
		this.img.pixel_size = v.icon_size();
		this.box.append(this.img);
		this.box.append(this.lbl);
		var click = new Gtk.GestureClick();
		click.button = 0;
		click.released.connect(() => v.activate_item(this.item, (int) click.get_current_button()));
		this.box.add_controller(click);
		add_long_press(this.box, (x, y) => {
			v.activate_item(this.item, 3);
			return true;
		});
		var wheel = new Gtk.EventControllerScroll(Gtk.EventControllerScrollFlags.VERTICAL);
		wheel.scroll.connect((dx, dy) => {
			if (dy != 0) v.activate_item(this.item, dy < 0 ? 4 : 5);
			return true;
		});
		this.box.add_controller(wheel);
	}

	public void show(View v, Item it) {
		if (this.item == it) return;
		if (this.item != null && this.item.klass != "") this.box.remove_css_class(this.item.klass);
		if (it.klass != "" && Lex.valid_id(it.klass)) this.box.add_css_class(it.klass);
		this.item = it;
		if (it.icon != this.icon) {
			this.icon = it.icon;
			this.img.clear();
			if (it.icon != "") v.screen.icons.request(this.img, it.icon, v.icon_size());
		}
		this.img.visible = it.icon != "";
		string markup = item_markup(it, it.text, v.ansi(), v.get_str("symbol-font"),
			int.parse(v.get_str("symbol-pad")));
		if (it.spacing > 0) markup = "<span letter_spacing=\"%d\">%s</span>".printf(it.spacing * Pango.SCALE, markup);
		this.lbl.set_markup(markup);
		if (it.hover) this.box.remove_css_class("still");
		else this.box.add_css_class("still");
		this.lbl.visible = it.text != "";
		this.lbl.ellipsize = it.ellipsize ? Pango.EllipsizeMode.END : Pango.EllipsizeMode.NONE;
		Tips.set(this.box, it.tip != "" ? printable(it.tip) : "");
		// an item with nothing to show takes no room
		this.box.visible = it.text != "" || it.icon != "";
	}
}

class BarLayout : Layout {
	private Gtk.CenterBox box = new Gtk.CenterBox();
	private Gtk.Box[] side = new Gtk.Box[3];
	private HashTable<string, BarCell> made = new HashTable<string, BarCell>(str_hash, str_equal);

	public BarLayout(View v) {
		this.view = v;
		// `gap=N': N pixels between items and no padding of their own
		string gap = v.get_str("gap");
		int spacing = gap == "" ? 4 : int.parse(gap).clamp(0, 200);
		for (int i = 0; i < 3; i++) this.side[i] = hbox(spacing);
		this.box.start_widget = this.side[0];
		this.box.center_widget = this.side[1];
		this.box.end_widget = this.side[2];
		this.box.add_css_class("bar");
		if (gap != "") {
			this.box.add_css_class("flush");
			v.add_css_class("bare");
		}
		this.box.hexpand = true;
		this.box.vexpand = true;
		this.widget = this.box;
	}

	public override void update() {
		var seen = new HashTable<string, bool>(str_hash, str_equal);
		BarCell[,] order = new BarCell[3, this.view.items.length];
		int[] n = { 0, 0, 0 };
		foreach (unowned Item it in this.view.items.data) {
			if (it.at == "toolbar") continue;
			// a space is not part of an id: the two kinds of key never meet
			string k = it.id != "" ? it.id : " %p".printf(it);
			var cell = this.made[k];
			if (cell == null) {
				cell = new BarCell(this.view);
				this.made[k] = cell;
			}
			cell.show(this.view, it);
			seen[k] = true;
			int r = it.at == "center" ? 1 : it.at == "right" ? 2 : 0;
			order[r, n[r]++] = cell;
		}
		for (int r = 0; r < 3; r++) {
			Gtk.Widget? prev = null;
			for (int i = 0; i < n[r]; i++) {
				var w = order[r, i].box;
				if (w.get_parent() != this.side[r]) {
					if (w.get_parent() != null) ((Gtk.Box) w.get_parent()).remove(w);
					this.side[r].insert_child_after(w, prev);
				} else if (w.get_prev_sibling() != prev) {
					this.side[r].reorder_child_after(w, prev);
				}
				prev = w;
			}
		}
		var gone = new GenericArray<string>();
		this.made.foreach((k, c) => { if (!seen.contains(k)) gone.add(k); });
		foreach (unowned string k in gone.data) {
			var cell = this.made.take(k);
			if (cell != null && cell.box.get_parent() != null) ((Gtk.Box) cell.box.get_parent()).remove(cell.box);
		}
	}
}

class TextLayout : Layout {
	private Gtk.TextView tv = new Gtk.TextView();
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();
	private int done = 0;

	public TextLayout(View v) {
		this.view = v;
		this.tv.editable = false;
		this.tv.cursor_visible = false;
		this.tv.monospace = true;
		this.tv.add_css_class("textview");
		this.sw.child = this.tv;
		this.sw.vexpand = true;
		this.sw.hexpand = true;
		this.sw.propagate_natural_height = true;
		this.widget = this.sw;
	}

	public override bool wants_items() { return true; }

	public override void clear() {
		this.done = 0;
		this.tv.buffer.text = "";
	}

	public override void update() {
		if (this.done > this.view.items.length) this.clear();
		bool ansi = this.view.ansi();
		for (; this.done < this.view.items.length; this.done++) {
			string line = this.view.items[this.done].text + "\n";
			if (ansi) ansi_append(this.tv.buffer, line);
			else {
				Gtk.TextIter end;
				this.tv.buffer.get_end_iter(out end);
				this.tv.buffer.insert(ref end, printable(line.substring(0, line.length - 1)) + "\n", -1);
			}
		}
	}

	public override void scroll(uint pos) {
		var a = this.sw.vadjustment;
		a.value += ((int) pos - (int) this.view.sel.selected) * 20;
	}
}

// Images: the item under the cursor, fitted; left and right step through
class ImageLayout : Layout {
	private Gtk.Picture pic = new Gtk.Picture();
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();
	private Item? showing = null;
	private ImageJob? job = null;
	private double factor = 1.0;
	private ulong sig = 0;

	public ImageLayout(View v) {
		this.view = v;
		this.pic.can_shrink = true;
		this.pic.content_fit = Gtk.ContentFit.SCALE_DOWN;
		this.sw.child = this.pic;
		this.sw.vexpand = true;
		this.sw.hexpand = true;
		this.sw.add_css_class("imageview");
		this.widget = this.sw;
		this.sig = v.sel.notify["selected-item"].connect(() => this.update());
	}

	public override void stop() {
		if (this.sig != 0) SignalHandler.disconnect(this.view.sel, this.sig);
		this.sig = 0;
		if (this.job != null) this.job.cancel.cancel();
		this.job = null;
	}

	public override void update() {
		var it = this.view.current();
		if (it == this.showing) return;
		if (this.job != null) this.job.cancel.cancel();
		this.job = null;
		this.showing = it;
		this.factor = 1.0;
		if (it == null) {
			this.pic.set_size_request(-1, -1);
			this.pic.paintable = null;
			return;
		}
		// the picture before stays until this one is ready
		this.job = Images.load(this.view.full_path(it), (pb) => {
			this.pic.set_size_request(-1, -1);
			this.pic.paintable = pb == null ? null : texture_from_pixbuf(pb);
		});
	}

	public override bool zoom(int d) {
		if (this.pic.paintable == null) return true;
		this.factor = (this.factor * (d > 0 ? 1.25 : 0.8)).clamp(0.1, 16);
		if (this.factor <= 1.0) {
			this.pic.set_size_request(-1, -1);
		} else {
			this.pic.set_size_request((int) (this.sw.get_width() * this.factor), (int) (this.sw.get_height() * this.factor));
		}
		this.pic.content_fit = this.factor > 1 ? Gtk.ContentFit.CONTAIN : Gtk.ContentFit.SCALE_DOWN;
		return true;
	}
}

class TermLayout : Layout {
	private TermSurface? term = null;
	private Gtk.Box box = vbox();

	public TermLayout(View v) {
		this.view = v;
		this.box.hexpand = true;
		this.box.vexpand = true;
		this.widget = this.box;
		this.widget.focusable = true;
	}

	public override void update() {
		if (this.term != null) return;
		var v = this.view;
		if (!v.screen.host.can_run()) return;
		if (v.screen.host.depth() + 1 > Limit.DEPTH) {
			this.box.append(label("terminals are nested too deeply"));
			return;
		}
		string[] cmd = v.term_cmd.length > 0 ? v.term_cmd : TermSurface.shell();
		this.term = new TermSurface(cmd, v.screen.host.depth() + 1, v.screen.config, v.base_dir());
		this.term.exited.connect((st) => {
			if (!v.closed) v.screen.close_view(v);
		});
		this.box.append(this.term);
		this.term.vte.grab_focus();
		this.widget.focusable = false;
	}

	public override void stop() {
		if (this.term != null) this.term.shutdown();
	}
}

// HTML items through the web module, loaded only when first needed
class WebLayout : Layout {
	[CCode (has_target = false)]
	private delegate Gtk.Widget NewFunc(string base_dir);
	[CCode (has_target = false)]
	private delegate void LoadFunc(Gtk.Widget w, string html);
	private static Module? module = null;
	private Gtk.Box box = vbox();
	private Gtk.Widget? web = null;
	private int done = -1;

	public WebLayout(View v) {
		this.view = v;
		this.box.hexpand = true;
		this.box.vexpand = true;
		this.widget = this.box;
	}

	public override bool wants_items() { return true; }
	public override void clear() { this.done = -1; }

	public override void update() {
		if (this.done == this.view.items.length) return;
		this.done = this.view.items.length;
		if (!this.view.screen.host.can_run()) {
			this.note("web content needs a trusted source");
			return;
		}
		if (module == null) {
			foreach (var dir in module_dirs()) {
				module = Module.open(dir + "/ntrm-web.so", ModuleFlags.LAZY);
				if (module != null) break;
			}
			if (module == null) {
				this.note("the web module is not installed (make WEB=1)");
				return;
			}
			module.make_resident();
		}
		void* p_new = null;
		void* p_load = null;
		if (!module.symbol("ntrm_web_new", out p_new) || !module.symbol("ntrm_web_load", out p_load)) return;
		if (this.web == null) {
			this.web = ((NewFunc) p_new)(this.view.base_dir());
			this.web.hexpand = true;
			this.web.vexpand = true;
			this.box.append(this.web);
		}
		var html = new StringBuilder();
		foreach (unowned Item it in this.view.items.data) html.append(it.text).append_c('\n');
		((LoadFunc) p_load)(this.web, html.str);
	}

	private void note(string s) {
		remove_children(this.box);
		this.box.append(label(s, "empty"));
	}

	private static string[] module_dirs() {
		string exe = "";
		try {
			exe = Path.get_dirname(FileUtils.read_link("/proc/self/exe"));
		} catch (FileError e) {}
		return { exe, exe + "/../lib/ntrm" };
	}
}
