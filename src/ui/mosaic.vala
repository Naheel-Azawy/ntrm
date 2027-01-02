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

// What has its own place in a group. Not styled as an item of a list: a theme
// may leave room around those
class PlacedCell : MosaicCell {
	private const float LINE = 4;
	private const float ROUND = 10;   // outside; what is in it has square corners, which the line covers
	public double shown = 1;   // of how it is marked, while zooming
	public bool single = true;   // the pointer moves the cursor: no mark of its own

	static construct {
		set_css_name("placed");
	}

	public override void state_flags_changed(Gtk.StateFlags was) {
		base.state_flags_changed(was);
		this.queue_draw();
	}

	// the one under the cursor is lit, the one under the pointer less so
	public override void snapshot(Gtk.Snapshot s) {
		base.snapshot(s);
		var state = this.get_state_flags();
		bool on = (state & Gtk.StateFlags.SELECTED) != 0, near = !this.single && (state & Gtk.StateFlags.PRELIGHT) != 0;
		float w = this.get_width(), h = this.get_height(), out_by = on ? LINE : 0;
		float shown = (float) this.shown;
		s.append_color({ 0, 0, 0, shown * (on ? 0f : near ? 0.15f : 0.4f) }, { { 0, 0 }, { w, h } });
		if (!on && !near) return;
		s.append_color({ 1, 1, 1, shown * (on ? 0.1f : 0.05f) }, { { 0, 0 }, { w, h } });
		var line = Theme.now().mark;
		line.alpha = shown * (on ? 1f : 0.6f);
		float wide = on ? LINE : LINE / 2;
		Gsk.RoundedRect edge = {};
		edge.init_from_rect({ { -out_by, -out_by }, { w + 2 * out_by, h + 2 * out_by } }, on ? ROUND : 0);
		s.append_border(edge, { wide, wide, wide, wide }, { line, line, line, line });
	}
}

// The backdrop and the name of a group
class GroupCell : Gtk.Box {
	public Gtk.Box frame = new Gtk.Box(Gtk.Orientation.VERTICAL, 0);
	public Gtk.Label lbl = new Gtk.Label("");
	public Group? group = null;

	static construct {
		set_css_name("group");
	}

	public GroupCell() {
		Object(orientation: Gtk.Orientation.VERTICAL, spacing: 6);
		this.frame.add_css_class("frame");
		this.frame.vexpand = true;
		this.frame.halign = Gtk.Align.CENTER;
		this.lbl.ellipsize = Pango.EllipsizeMode.END;
		this.append(this.frame);
		this.append(this.lbl);
	}
}

class MosaicBox : Gtk.Widget {
	private const int GAP = 12;
	private const int GROUP_GAP = 24;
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
	private Groups? inside = null;   // the items at their places, if there are groups
	private GenericArray<Group> shown = new GenericArray<Group>();   // that have items
	private GenericArray<GroupCell> group_cells = new GenericArray<GroupCell>();
	private const double ZOOM_OUT = 200 * 1000;   // how long it takes
	private const double ZOOM_IN = 150 * 1000;
	private const int64 FRAME = 32 * 1000;    // the most of it in one frame, however late that is
	private bool zoomed = false;     // out, which is done once
	private double zoom = 1;         // how far it got
	private double zoom_in = -1;     // what there is to zoom in: less if it was still going out
	private int zoom_group = -1;     // from, or into, which of `shown'
	private Graphene.Rect zoom_to = {};   // where that was last put: measuring packs too
	private int64 zoom_last = 0;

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

	private void drop_cells() {
		this.cells.foreach((it, cell) => {
			this.rows.unbind(cell.row);
			cell.unparent();
		});
		this.cells.remove_all();
		foreach (unowned MosaicCell cell in this.spare.data) cell.unparent();
		this.spare.length = 0;
	}

	private MosaicCell make(bool placed = false) {
		var cell = placed ? new PlacedCell() : new MosaicCell();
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
		bool grouped = this.view.group_list.length > 0;
		if (grouped != (this.inside != null)) this.drop_cells();   // of the other kind
		this.inside = null;
		this.shown.length = 0;
		if (grouped) {
			this.refresh_groups();
			return;
		}
		foreach (unowned GroupCell g in this.group_cells.data) g.set_child_visible(false);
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

	// a tile for each group that has items
	private void refresh_groups() {
		var by_group = new HashTable<string, GenericArray<Item>>(str_hash, str_equal);
		for (uint i = 0; i < this.view.store.n_items; i++) {
			var it = (Item) this.view.store.get_item(i);
			if (!this.view.groups.contains(it.group)) continue;
			if (!by_group.contains(it.group)) by_group[it.group] = new GenericArray<Item>();
			it.place = i;
			by_group[it.group].add(it);
		}
		var groups = new GenericArray<GroupTile>();
		var tiles = new GenericArray<Tile>();
		int[] entry = {};
		foreach (unowned Group g in this.view.group_list.data) {
			unowned GenericArray<Item>? items = by_group[g.name];
			if (items == null) continue;
			// in the order they came, which a search changes
			items.sort_with_data((a, b) => a.order - b.order);
			int enter = -1;
			foreach (unowned Item it in items.data) {
				var t = new Tile();
				t.at = (int) it.place;
				t.row = groups.length;
				t.w = it.width > 0 ? it.width : g.width;
				t.h = it.height > 0 ? it.height : g.height;
				t.cx = it.x + t.w / 2;
				t.cy = it.y + t.h / 2;
				if (g.cursor != "" && this.view.value_of(it) == g.cursor) enter = tiles.length;
				tiles.add(t);
			}
			entry += enter;
			groups.add(new GroupTile(g.width, g.height));
			this.shown.add(g);
			if (this.group_cells.length < groups.length) this.group_cells.add(this.make_group());
		}
		for (int i = groups.length; i < this.group_cells.length; i++) this.group_cells[i].set_child_visible(false);
		var list = new GenericArray<Tile>();
		foreach (unowned GroupTile g in groups.data) list.add(g);
		this.mosaic = new Mosaic((owned) list);
		this.inside = new Groups(groups, tiles, entry);
	}

	// one click on the free space or the name goes where the arrows would
	private GroupCell make_group() {
		var cell = new GroupCell();
		cell.set_parent(this);
		var click = new Gtk.GestureClick();
		click.released.connect((n, x, y) => {
			if (!this.rows.one_click() || !cell.contains(x, y) || this.inside == null) return;
			for (int i = 0; i < this.inside.tiles.length; i++) {
				if (this.shown[this.inside.tiles[i].row] != cell.group) continue;
				int enter = this.inside.entry[this.inside.tiles[i].row];
				this.view.sel.selected = this.inside.tiles[enter >= 0 ? enter : i].at;
				this.view.accept("mouse-1");
				return;
			}
		});
		cell.add_controller(click);
		return cell;
	}

	private int name_height() {
		int h;
		if (this.group_cells.length == 0) return 0;
		this.group_cells[0].lbl.measure(Gtk.Orientation.VERTICAL, -1, out h, null, null, null);
		return h + this.group_cells[0].spacing;
	}

	private int pack(int width, int height) {
		if (this.stale) this.refresh();
		if (this.inside != null) return this.pack_groups(width, height);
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

	private int pack_groups(int width, int height) {
		int below = this.name_height();
		string now = "%d %d %d".printf(width, height, below);
		if (now == this.packed) return this.high;
		this.packed = now;
		this.high = this.mosaic.pack(width, height, 0, below, GROUP_GAP, this.view.icon_size());
		foreach (unowned GroupTile g in this.inside.groups.data) g.frame(below);
		foreach (unowned Tile t in this.inside.tiles.data) this.inside.groups[t.row].put(t);
		return this.high;
	}

	// what has a cell, each after what it is over; the one under the cursor is over all,
	// unless the pointer put it there: it would hide what can be pointed at
	private GenericArray<Tile> spots() {
		if (this.inside == null) return this.mosaic.tiles;
		var all = new GenericArray<Tile>();
		unowned Tile? top = null;
		foreach (unowned Tile t in this.inside.tiles.data) {
			if (!this.view.by_pointer && t.at == (int) this.view.sel.selected) top = t;
			else all.add(t);
		}
		if (top != null) all.add(top);
		return all;
	}

	private void allocate_groups(double top, double bottom) {
		unowned Gtk.Widget? last = null;
		for (int i = 0; i < this.shown.length; i++) {
			unowned GroupTile t = this.inside.groups[i];
			unowned GroupCell cell = this.group_cells[i];
			cell.group = this.shown[i];
			bool near = t.y + t.ch >= top && t.y <= bottom;
			cell.set_child_visible(near);
			if (cell.get_prev_sibling() != last) cell.insert_after(this, last);
			last = cell;
			if (!near) continue;
			this.name_group(i);
			cell.frame.set_size_request(t.fw, t.fh);
			int least;
			cell.measure(Gtk.Orientation.HORIZONTAL, -1, out least, null, null, null);
			cell.measure(Gtk.Orientation.VERTICAL, -1, out least, null, null, null);
			cell.allocate(t.cw, t.y + t.ch - t.fy, -1, new Gsk.Transform().translate({ t.x, t.fy }));
		}
	}

	// From the group that is open now, as it is, to all of them
	private void start_zoom() {
		if (this.zoomed) return;
		this.zoomed = true;
		for (int i = 0; i < this.shown.length; i++) if (this.shown[i].open) this.zoom_group = i;
		if (this.zoom_group >= 0) this.animate(ZOOM_OUT);
	}

	// Into the group of an item, or the one that is open; then the view closes
	public bool leave(Item? it) {
		int to = -1;
		this.settle(this.get_width(), this.get_height());
		for (int i = 0; i < this.shown.length && this.inside != null; i++) {
			unowned Group g = this.shown[i];
			if (g.placed && (it != null ? g.name == it.group : g.open)) to = i;
		}
		if (to < 0) return false;
		double left = this.moving() && to == this.zoom_group ? this.zoom_at() : 1;
		this.zoom_group = to;
		this.place_zoom();
		this.zoom_in = left;
		if (this.animate(ZOOM_IN)) return true;
		this.zoom_in = -1;
		return false;
	}

	private uint ticking = 0;

	private bool animate(double time) {
		if (!this.get_settings().gtk_enable_animations) return false;
		if (this.ticking != 0) this.remove_tick_callback(this.ticking);
		this.zoom = 0;
		this.zoom_last = 0;
		this.clip(false);
		bool report = Environment.get_variable("NTRM_FRAMES") != null;
		string times = "";
		this.ticking = this.add_tick_callback((w, clock) => {
			int64 now = clock.get_frame_time();
			if (report && this.zoom_last > 0) times += " %.0f".printf((now - this.zoom_last) / 1000.0);
			if (this.zoom >= 1) {
				// what it ended at has been drawn
				this.ticking = 0;
				if (report) stderr.printf("%s, ms per frame:%s\n", this.get_native().get_renderer().get_type().name(), times);
				if (this.zoom_in >= 0) this.view.screen.left(this.view);
				else this.clip(true);
				return false;
			}
			// what is drawn first may take a while: it is not to be a jump
			if (this.zoom_last > 0) this.zoom += int64.min(now - this.zoom_last, this.zoom > 0 ? FRAME : FRAME / 2) / time;
			this.zoom_last = now;
			if (this.zoom > 1 || this.inside == null || this.zoom_group >= this.shown.length) this.zoom = 1;
			double at = this.zoom_at();
			this.cells.foreach((it, cell) => {
				((PlacedCell) cell).shown = at;
				cell.row.img.quick = this.moving();
				cell.queue_draw();
			});
			foreach (unowned GroupCell g in this.group_cells.data) g.lbl.opacity = at;
			this.queue_draw();
			return true;
		});
		return true;
	}

	// what is zoomed is as large as the window
	private void clip(bool on) {
		for (var w = this.get_parent(); w != null; w = w.get_parent()) {
			w.overflow = on ? Gtk.Overflow.HIDDEN : Gtk.Overflow.VISIBLE;
			if (w is Gtk.ScrolledWindow) break;
		}
	}

	public bool moving() { return this.zoom < 1 || this.zoom_in >= 0; }

	// 0 is the group as it is in the window, 1 all of them. Fast, then slower
	private double zoom_at() {
		double left = (1 - this.zoom) * (1 - this.zoom);
		return this.zoom_in >= 0 ? this.zoom_in * left : 1 - left;
	}

	private void place_zoom() {
		unowned GroupTile g = this.inside.groups[this.zoom_group];
		this.zoom_to = { { g.fx, g.fy }, { g.fw, g.fh } };
	}

	public override void snapshot(Gtk.Snapshot s) {
		var here = Graphene.Point.zero();
		if (!this.moving() || this.inside == null || this.zoom_group >= this.shown.length || !this.compute_point((Gtk.Widget) this.get_root(), { 0, 0 }, out here)) {
			base.snapshot(s);
			return;
		}
		unowned Group g = this.shown[this.zoom_group];
		float to_x = this.zoom_to.origin.x, to_y = this.zoom_to.origin.y, to_w = this.zoom_to.size.width;
		double at = this.zoom_at(), dense = this.get_scale_factor();
		double x = g.x / dense - here.x, y = g.y / dense - here.y;
		double k = (g.width / dense * (1 - at) + to_w * at) / to_w;
		s.save();
		s.translate({ (float) (x * (1 - at) + to_x * at - to_x * k), (float) (y * (1 - at) + to_y * at - to_y * k) });
		s.scale((float) k, (float) k);
		base.snapshot(s);
		s.restore();
	}

	// its own name, and that of its item under the cursor
	private void name_group(int i) {
		var cur = this.view.current();
		string text = this.shown[i].text;
		bool here = cur != null && cur.group == this.shown[i].name;
		if (here) text += (text == "" ? "" : ": ") + cur.shown(this.view.field("label"));
		unowned GroupCell cell = this.group_cells[i];
		text = printable(text);
		if (cell.lbl.label != text) cell.lbl.label = text;
		if (here) cell.add_css_class("current");
		else cell.remove_css_class("current");
	}

	// at least as high as with the smallest pictures: the rest is for the view to give
	public override void measure(Gtk.Orientation o, int for_size, out int min, out int nat,
	                             out int min_base, out int nat_base) {
		min = nat = o == Gtk.Orientation.HORIZONTAL ? 1 : this.pack(for_size > 0 ? for_size : int.max(1, this.get_width()), 0);
		min_base = nat_base = -1;
	}

	// What is measured is packed too: back to how it is shown
	private void settle(int width, int height) {
		// what scrolls has the smallest pictures: nothing to search for
		if (this.pack(width, 0) < height) this.pack(width, height);
	}

	// only what is on the screen, or near it, has a cell
	public override void size_allocate(int width, int height, int baseline) {
		this.settle(width, height);
		double near = this.scroll.page_size / 2;
		double top = this.scroll.value - near, bottom = this.scroll.value + this.scroll.page_size + near;
		var now = new HashTable<Item, MosaicCell>(direct_hash, direct_equal);
		Tile[] seen = {};
		if (this.inside != null) {
			this.start_zoom();
			this.allocate_groups(top, bottom);
			if (this.moving() && this.zoom_group < this.shown.length) this.place_zoom();
		}
		var spots = this.spots();   // (held: the loop does not)
		foreach (unowned Tile t in spots.data) {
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
		unowned Gtk.Widget? last = this.shown.length == 0 ? null : this.group_cells[this.shown.length - 1];
		foreach (unowned Tile t in seen) {
			var it = (Item) this.view.store.get_item(t.at);
			var cell = this.cells[it];
			bool selected = t.at == (int) this.view.sel.selected;
			if (cell == null) {
				cell = this.spare.length > 0 ? this.spare.steal_index(this.spare.length - 1) : this.make(this.inside != null);
				this.cells[it] = cell;
				cell.set_child_visible(true);
				cell.asked = 0;
				cell.row.img.clear();
				this.rows.bind(cell.row, it, selected);
				if (this.inside != null) {
					((PlacedCell) cell).shown = this.zoom_at();
					((PlacedCell) cell).single = this.rows.one_click();
				}
				cell.row.img.quick = this.moving();
			}
			cell.row.at = t.at;
			this.show_cursor(cell, selected);
			if (this.inside != null) {
				cell.row.lbl.visible = cell.row.sub.visible = false;
				cell.row.img.stretch = !named(this.view, it);   // its place is rounded to pixels
				if (cell.get_prev_sibling() != last) cell.insert_after(this, last);
				last = cell;
			}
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
		// those in groups come in about the size they are shown at
		if (this.inside != null) size = 2048;
		if (named(this.view, it)) size = int.min(size, NAMED_MOST);
		if (size <= cell.asked) return;
		cell.asked = size;
		if (this.inside != null && this.view.screen.icons.now(cell.row.img, it.icon, size)) return;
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
		if (this.inside != null) this.queue_allocate();
	}

	public void scroll_to(int pos) {
		// (nor is there a place to scroll to before it is shown)
		if (this.stale || this.scroll.page_size <= 0) this.want = pos;
		else this.reveal(pos);
	}

	private void reveal(int pos) {
		this.settle(this.get_width(), this.get_height());
		var spots = this.spots();   // (held: the loop does not)
		foreach (unowned Tile t in spots.data) {
			if (t.at == pos && this.inside != null) {
				unowned GroupTile g = this.inside.groups[t.row];
				this.scroll.clamp_page(g.y - GROUP_GAP, g.y + g.ch + GROUP_GAP);
			} else if (t.at == pos) this.scroll.clamp_page(t.y - GAP, t.y + t.ch + GAP);
		}
	}

	private bool cursor_shown() {
		var spots = this.spots();   // (held: the loop does not)
		foreach (unowned Tile t in spots.data)
			if (t.at == (int) this.view.sel.selected)
				return t.y + t.ch > this.scroll.value && t.y < this.scroll.value + this.scroll.page_size;
		return false;
	}

	public int go(string way, int pos) {
		int page = (int) this.scroll.page_size;
		this.settle(this.get_width(), this.get_height());
		return this.inside != null ? this.inside.go(way, pos, page) : this.mosaic.go(way, pos, page);
	}

	public void pointed() {
		if (this.inside != null) this.queue_allocate();
	}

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
	public override bool leave(Item? it) { return this.box.leave(it); }
	public override void pointed() { this.box.pointed(); }
	public override bool moving() { return this.box.moving(); }
}
