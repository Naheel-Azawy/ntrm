// `layout=mosaic': every picture in its own shape, all of them as large as the
// view allows. Mosaic (src/core) decides where they go.

// the cell around a row, styled as that of a grid
class MosaicCell : Gtk.Box {
	public RowBox row = new RowBox();
	public int asked = 0;   // the size its picture was last asked for

	static construct {
		set_css_name("child");
	}
}

class MosaicBox : Gtk.Widget {
	private const int GAP = 12;
	private const int NAMED_MOST = 256;   // an icon of the theme gets no larger

	private unowned View view;
	private unowned Gtk.Adjustment scroll;
	private Rows rows;
	private MosaicCell probe;   // never shown: the room a cell needs around its picture
	private Mosaic mosaic = new Mosaic(new GenericArray<Tile>());
	private HashTable<Item, MosaicCell> cells = new HashTable<Item, MosaicCell>(direct_hash, direct_equal);
	private GenericArray<MosaicCell> spare = new GenericArray<MosaicCell>();
	private bool stale = true;    // the items or their shapes are others
	private string packed = "";   // what it was last packed for
	private int high = 0;         // and the height that took
	private int want = -1;        // to be scrolled to

	static construct {
		set_css_name("gridview");
	}

	public MosaicBox(View v, Rows rows, Gtk.Adjustment scroll) {
		this.view = v;
		this.rows = rows;
		this.scroll = scroll;
		this.add_css_class("itemview");
		this.add_css_class("mosaic");
		this.probe = this.make();
		this.probe.row.lbl.label = "X";
		this.probe.row.sub.label = "X";
		this.probe.set_child_visible(false);
		v.sel.items_changed.connect(() => this.reshape());
		v.sel.notify["selected"].connect(() => this.mark_cursor());
		scroll.value_changed.connect(() => this.queue_allocate());
	}

	public override void dispose() {
		while (this.get_first_child() != null) this.get_first_child().unparent();
		base.dispose();
	}

	private void reshape() {
		this.stale = true;
		this.queue_resize();
	}

	private MosaicCell make() {
		var cell = new MosaicCell();
		var row = cell.row;
		row.handle = true;
		row.orientation = Gtk.Orientation.VERTICAL;
		row.spacing = 4;
		row.hexpand = true;
		row.add_css_class("itemrow");
		row.img = new IconPic();
		row.img.fill = true;
		row.img.vexpand = true;
		row.lbl = new Gtk.Label("");
		row.lbl.ellipsize = Pango.EllipsizeMode.END;
		row.sub = new Gtk.Label("");
		row.sub.add_css_class("sub");
		row.sub.ellipsize = Pango.EllipsizeMode.END;
		row.append(row.img);
		row.append(row.lbl);
		row.append(row.sub);
		cell.append(row);
		cell.set_parent(this);
		this.rows.attach(row);
		// one click opens, or else (files, multiple choice) selects
		var click = new Gtk.GestureClick();
		click.pressed.connect((n, x, y) => {
			if (this.rows.one_click()) return;
			this.view.sel.selected = row.position();
			if (n == 2) this.view.accept("mouse-1");
		});
		row.add_controller(click);
		row.img.pictured.connect((ratio) => {
			if (row.item == null || row.item.height > 0 || row.item.ratio == ratio) return;
			row.item.ratio = ratio;
			// what moves does not take the cursor off the screen
			if (this.want < 0 && this.cursor_shown()) this.want = (int) this.view.sel.selected;
			this.reshape();
		});
		return cell;
	}

	private static bool named(View v, Item it) { return !it.icon.has_prefix("/") && !v.is_files(); }

	private void refresh() {
		this.stale = false;
		this.packed = "";
		var list = new GenericArray<Tile>();
		bool subs = false;
		for (int i = 0; i < (int) this.view.store.n_items; i++) {
			var it = (Item) this.view.store.get_item(i);
			var t = new Tile();
			t.at = i;
			t.w = it.width;
			t.h = it.height;
			t.ratio = it.ratio > 0 ? it.ratio : named(this.view, it) ? 1 : 1.5;
			t.placed = it.placed;
			t.cx = it.x + it.width / 2.0;
			t.cy = it.y + it.height / 2.0;
			list.add(t);
			if (it.sub != "") subs = true;
		}
		this.probe.row.sub.visible = subs;
		this.mosaic = new Mosaic((owned) list);
	}

	private int pack(int width, int height) {
		if (this.stale) this.refresh();
		int w, h, lbl;
		this.probe.measure(Gtk.Orientation.HORIZONTAL, -1, out w, null, null, null);
		this.probe.measure(Gtk.Orientation.VERTICAL, -1, out h, null, null, null);
		this.probe.row.lbl.measure(Gtk.Orientation.HORIZONTAL, -1, out lbl, null, null, null);
		string now = "%d %d %d %d".printf(width, height, w - lbl, h);
		if (now != this.packed) {
			this.packed = now;
			this.high = this.mosaic.pack(width, height, int.max(0, w - lbl), h, GAP, this.view.icon_size());
		}
		return this.high;
	}

	// at least as high as with the smallest pictures: the rest is for the view to give
	public override void measure(Gtk.Orientation o, int for_size, out int min, out int nat,
	                             out int min_base, out int nat_base) {
		min = nat = o == Gtk.Orientation.HORIZONTAL ? 1 : this.pack(for_size > 0 ? for_size : int.max(1, this.get_width()), 0);
		min_base = nat_base = -1;
	}

	// only what is on the screen, or near it, has a cell
	public override void size_allocate(int width, int height, int baseline) {
		// what scrolls has the smallest pictures: nothing to search for
		if (this.pack(width, 0) < height) this.pack(width, height);
		double near = this.scroll.page_size / 2;
		double top = this.scroll.value - near, bottom = this.scroll.value + this.scroll.page_size + near;
		var now = new HashTable<Item, MosaicCell>(direct_hash, direct_equal);
		Tile[] seen = {};
		foreach (unowned Tile t in this.mosaic.tiles.data) {
			if (t.y + t.ch < top || t.y > bottom) continue;
			seen += t;
			var it = (Item) this.view.store.get_item(t.at);
			var cell = this.cells[it];
			if (cell == null) continue;
			now[it] = cell;
			this.cells.remove(it);
		}
		this.cells.foreach((it, cell) => {
			this.rows.unbind(cell.row);
			cell.set_child_visible(false);
			this.spare.add(cell);
		});
		this.cells = now;
		foreach (unowned Tile t in seen) {
			var it = (Item) this.view.store.get_item(t.at);
			var cell = this.cells[it];
			bool selected = t.at == (int) this.view.sel.selected;
			if (cell == null) {
				cell = this.spare.length > 0 ? this.spare.steal_index(this.spare.length - 1) : this.make();
				this.cells[it] = cell;
				cell.set_child_visible(true);
				cell.asked = 0;
				cell.row.img.clear();
				this.rows.bind(cell.row, it, selected);
			}
			cell.row.at = t.at;
			this.show_cursor(cell, selected);
			int least;
			cell.measure(Gtk.Orientation.HORIZONTAL, -1, out least, null, null, null);
			cell.measure(Gtk.Orientation.VERTICAL, -1, out least, null, null, null);
			cell.allocate(t.cw, t.ch, -1, new Gsk.Transform().translate({ t.x, t.y }));
			this.ask(cell, it);
		}
		if (this.want >= 0) {
			int pos = this.want;
			this.want = -1;
			Idle.add(() => {
				this.reveal(pos);
				return false;
			});
		}
	}

	// A picture is read again only when it has to be sharper: twice as large
	// each time, so that few sizes are made of one
	private void ask(MosaicCell cell, Item it) {
		int side = int.max(cell.row.img.get_width(), cell.row.img.get_height()), size = 128;
		while (size < side && size < 2048) size *= 2;
		if (named(this.view, it)) size = int.min(size, NAMED_MOST);
		if (size <= cell.asked) return;
		cell.asked = size;
		this.rows.load_icon(cell.row, it, size);
	}

	private void show_cursor(MosaicCell cell, bool selected) {
		if (selected) cell.set_state_flags(Gtk.StateFlags.SELECTED, false);
		else cell.unset_state_flags(Gtk.StateFlags.SELECTED);
		cell.row.picked(selected);
	}

	private void mark_cursor() {
		var cur = this.view.current();
		this.cells.foreach((it, cell) => this.show_cursor(cell, it == cur));
	}

	public void scroll_to(int pos) {
		if (this.stale) this.want = pos;
		else this.reveal(pos);
	}

	private void reveal(int pos) {
		foreach (unowned Tile t in this.mosaic.tiles.data) {
			if (t.at == pos) this.scroll.clamp_page(t.y - GAP, t.y + t.ch + GAP);
		}
	}

	private bool cursor_shown() {
		foreach (unowned Tile t in this.mosaic.tiles.data)
			if (t.at == (int) this.view.sel.selected)
				return t.y + t.ch > this.scroll.value && t.y < this.scroll.value + this.scroll.page_size;
		return false;
	}

	public int go(string way, int pos) { return this.mosaic.go(way, pos, (int) this.scroll.page_size); }

	public RowBox? row_of(Item? it) {
		var cell = it == null ? null : this.cells[it];
		return cell == null ? null : cell.row;
	}
}

class MosaicLayout : Layout {
	private Gtk.ScrolledWindow sw = new Gtk.ScrolledWindow();
	private MosaicBox box;

	public MosaicLayout(View v) {
		this.view = v;
		var rows = new Rows(v);
		this.box = new MosaicBox(v, rows, this.sw.vadjustment);
		this.sw.child = this.box;
		this.sw.hscrollbar_policy = Gtk.PolicyType.NEVER;
		this.sw.vexpand = true;
		this.sw.hexpand = true;
		this.widget = this.sw;
		rows.drop_target(this.sw);
		this.sw.vadjustment.value_changed.connect(() => this.icons_first(this.sw));
	}

	public override void update() { this.icons_first(this.sw); }
	public override void scroll(uint pos) { this.box.scroll_to((int) pos); }
	public override int go(string way, int pos) { return this.box.go(way, pos); }
	public override Gtk.Widget? cursor_widget() { return this.box.row_of(this.view.current()); }
}
