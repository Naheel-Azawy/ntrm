// The window host: a view (or a split of views) or a terminal, and the frame
// settings of `:: window'.

class Frame : Gtk.Window, Host {
	private Invocation inv;
	private Config config;
	private Stage? screen = null;
	private TermSurface? term = null;
	private Session? session = null;
	private MainLoop loop;
	private HashTable<string, string> frame = new HashTable<string, string>(str_hash, str_equal);
	private bool shown = false;
	private bool was_active = false;
	private bool watching_focus = false;
	private bool quitting = false;
	public int status = 0;

	public Frame(Invocation inv, Config config, MainLoop loop) {
		Tips.watch(this);
		Theme.now().changed.connect(() => { if (this.colors != null) this.tint(); });
		this.inv = inv;
		this.config = config;
		this.loop = loop;
		this.add_css_class("ntrm");
		this.decorated = false;
		this.title = "ntrm";
	}

	public bool start() {
		foreach (unowned Cmd c in this.config.window.data) this.window_cmd(c);
		var keys = new Gtk.EventControllerKey();
		keys.key_pressed.connect((val, code, state) => {
			if (this.screen != null && val == Gdk.Key.Escape) {
				this.screen.abort();
				return true;
			}
			return false;
		});
		((Gtk.Widget) this).add_controller(keys);
		this.close_request.connect(() => {
			this.user_closed();
			return true;
		});

		if (this.inv.kind == Kind.TERM) return this.start_term();

		this.screen = new Stage(this, this.config);
		this.screen.ansi_default = this.inv.kind != Kind.MENU;
		foreach (unowned Cmd c in this.config.sets.data) this.screen.command(c, null);
		this.child = this.screen;
		this.session = new Session(this.inv);
		this.session.line.connect((l) => this.screen.feed(l));
		// `on-eof=close': the window lasts no longer than its writer
		this.session.input_end.connect(() => {
			if (this.get_key("on-eof") == "close") this.session.finish(this.session.status);
		});
		this.session.done.connect((st) => this.quit(st));
		this.session.child_gone.connect(() => {
			if (!this.shown) Timeout.add(250, () => {
				if (!this.shown) this.quit(this.session.status);
				return false;
			});
		});
		// nothing to show: a script that only used events must still end
		return this.session.start();
	}

	private bool start_term() {
		foreach (unowned string l in this.inv.preamble.data) {
			string err;
			var c = Lex.command(l.make_valid(), out err);
			if (c == null) continue;
			if (c.name == "term") this.config.apply_term(c);
			else if (c.name == "window") this.window_cmd(c);
		}
		this.add_css_class("term");
		this.term = new TermSurface(this.inv.cmd.length > 0 ? this.inv.cmd : TermSurface.shell(), 1,
			this.config, Environment.get_current_dir());
		this.term.whole = true;
		this.term.exited.connect((st) => this.quit(st));
		if (this.frame["title"] == null) this.term.title_changed.connect((t) => this.title = t);
		this.child = this.term;
		if (this.popup()) this.close_on_escape();
		// `lazy=on': no window until the program asks for a terminal
		if (this.get_key("lazy") == "on") {
			this.term.needed.connect(() => {
				this.open();
				this.term.vte.grab_focus();
			});
			this.term.start_hidden();
			return true;
		}
		this.open();
		this.term.vte.grab_focus();
		return true;
	}

	private string get_key(string k, string def = "") {
		return this.frame.contains(k) ? this.frame[k] : def;
	}

	private bool docked() { return this.get_key("dock") != ""; }

	// `popup=on': a terminal that leaves as a menu does
	private bool popup() { return this.term != null && this.get_key("popup") == "on"; }

	// floating unless told otherwise; terminals only as popups
	private bool floats() { return this.get_key("float", this.term == null || this.popup() ? "on" : "off") == "on"; }

	private string round_class = "";
	private Gtk.CssProvider? corners = null;

	// `radius=N': rounded corners on floating windows, 0 for square ones.
	// Without a compositor the corners would be black: they stay square
	private void set_corners() {
		if (this.round_class != "") this.remove_css_class(this.round_class);
		this.round_class = "";
		this.overflow = Gtk.Overflow.VISIBLE;
		int r = int.parse(this.get_key("radius", "10")).clamp(0, 48);
		var v = this.screen == null ? null : this.screen.shown_view();
		bool floating = !this.docked() && this.floats() && this.get_key("fullscreen") != "on" &&
			(this.term == null || this.popup() || this.get_key("place") != "") &&
			(v == null || v.layout_name() != "bar");
		if (r == 0 || !floating || !this.get_display().is_composited()) return;
		this.round_class = "round-%d".printf(r);
		if (this.corners == null) {
			this.corners = new Gtk.CssProvider();
			css_add_provider(this.get_display(), this.corners, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
		}
		this.corners.load_from_string("window.ntrm.%s { border-radius: %dpx; }".printf(this.round_class, r));
		this.add_css_class(this.round_class);
		this.overflow = Gtk.Overflow.HIDDEN;   // the content is cut to the corners
	}

	// before the terminal sees it
	private void close_on_escape() {
		var keys = new Gtk.EventControllerKey();
		keys.propagation_phase = Gtk.PropagationPhase.CAPTURE;
		keys.key_pressed.connect((val, code, state) => {
			if (val != Gdk.Key.Escape) return false;
			this.quit(0);
			return true;
		});
		((Gtk.Widget) this).add_controller(keys);
	}

	// size in pixels from `WxH' or percentages of the monitor
	private void geometry(Gdk.Rectangle mon, out int w, out int h) {
		var shown = this.screen == null ? null : this.screen.shown_view();
		string lay = this.screen == null ? "term" : "list";
		if (shown != null) lay = shown.layout_name();
		w = 0;
		h = 0;
		var p = this.get_key("size").split("x");
		if (p.length == 2 && p[1].has_suffix("c") && this.term != null) {
			// `COLSxROWSc': terminal cells; ask the terminal how big that is
			this.term.vte.set_size(int.parse(p[0]).clamp(1, 1000), int.parse(p[1]).clamp(1, 1000));
			int min, a, b;
			// (the window's own measure counts its border)
			((Gtk.Widget) this).measure(Gtk.Orientation.HORIZONTAL, -1, out min, out w, out a, out b);
			((Gtk.Widget) this).measure(Gtk.Orientation.VERTICAL, -1, out min, out h, out a, out b);
		} else if (p.length == 2) {
			w = p[0].has_suffix("%") ? mon.width * int.parse(p[0]) / 100 : int.parse(p[0]);
			// never wider than the screen, and measured at the width it gets
			w = int.min(w, mon.width);
			h = p[1].has_suffix("%") ? mon.height * int.parse(p[1]) / 100 : int.parse(p[1]);
			if (p[0] == "fit" && this.child != null) {
				w = shown != null ? shown.fit_width() : 0;
				if (w <= 0) {
					int min, a, b;
					((Gtk.Widget) this).measure(Gtk.Orientation.HORIZONTAL, -1, out min, out w, out a, out b);
				}
				w = w.clamp(int.min(240, mon.width), mon.width);
			}
			if (p[1] == "fit" && w > 0 && this.child != null) {
				// as high as what there is to show
				int min, nat, a, b;
				if (shown != null) shown.prepare_width(w);
				// (the window, not its child: its border counts)
				((Gtk.Widget) this).measure(Gtk.Orientation.VERTICAL, w, out min, out nat, out a, out b);
				// a docked bar is as low as its content
				h = nat.clamp(this.docked() ? 8 : 64, mon.height);
			}
		}
		if (w <= 0 || h <= 0) {
			if (this.term != null) {
				w = 0;       // VTE asks for 80x24 cells
				h = 0;
			} else if (lay == "grid" || lay == "mosaic" || lay == "image") {
				w = 720; h = 480;
			} else if (lay == "bar") {
				w = mon.width; h = 24;
			} else if (this.inv.kind == Kind.ASK) {
				w = 420; h = 170;
			} else {
				w = 520; h = 380;
			}
		}
		string edge = this.get_key("dock");
		if (edge != "" && this.get_key("size") == "") {
			if (edge == "top" || edge == "bottom") { w = mon.width; h = 24; }
			else { w = 48; h = mon.height; }
		}
		w = w > 0 ? w.clamp(16, mon.width) : w;
		h = h > 0 ? h.clamp(8, mon.height) : h;
	}

	// Windows are solid unless told otherwise; a theme may let floating ones
	// (not terminals, docked and tiled windows and bars) show what is behind
	// `picture=PATH' covers the window under everything else, tinted with the
	// background of the theme for the text to be read
	private Gdk.Texture? picture = null;

	private void load_picture() {
		string path = this.get_key("picture");
		if (!path.has_prefix("/")) return;
		this.picture = Images.plain(path, 64 * 1024 * 1024);
		if (this.picture == null) {
			var pb = Images.decode(path, 2048, false, 64 * 1024 * 1024);
			if (pb != null) this.picture = texture_from_pixbuf(pb);
		}
		if (this.picture != null) this.add_css_class("pictured");
	}

	public override void snapshot(Gtk.Snapshot s) {
		if (this.picture != null) {
			float w = this.get_width(), h = this.get_height();
			double k = double.max(w / this.picture.width, h / this.picture.height);
			float pw = (float) (this.picture.width * k), ph = (float) (this.picture.height * k);
			s.append_texture(this.picture, { { (w - pw) / 2, (h - ph) / 2 }, { pw, ph } });
			var tint = Theme.now().bg;
			tint.alpha = 0.3f;
			s.append_color(tint, { { 0, 0 }, { w, h } });
		}
		base.snapshot(s);
	}

	private void set_surface() {
		string want = this.get_key("solid");
		var v = this.screen == null ? null : this.screen.shown_view();
		bool floating = this.term == null && !this.docked() && this.get_key("float", "on") != "off" &&
			(v == null || v.layout_name() != "bar");
		if (want == "off") this.add_css_class("clear");
		else this.remove_css_class("clear");
		// what a floating window looks like is for the theme to say
		if (want == "" && floating) this.add_css_class("float");
		else this.remove_css_class("float");
	}

	private void open() {
		if (this.shown || this.quitting) return;
		this.shown = true;
		this.set_surface();
		this.load_picture();
		this.set_corners();
		var mon = X11.monitor(this.get_key("monitor"));
		int w, h;
		this.geometry(mon, out w, out h);
		int margin = int.parse(this.get_key("margin", "0"));
		// `margin=X,Y': unequal margins for `place=', as below a bar
		var sides = this.get_key("margin", "0").split(",");
		int margin_y = sides.length == 2 ? int.parse(sides[1]) : margin;
		string edge = this.get_key("dock");
		int x = mon.x + (mon.width - w) / 2, y = mon.y + (mon.height - h) / 2;
		// `place=south,east' and the like; opposite sides cancel out
		bool north, south, east, west;
		this.places(out north, out south, out east, out west);
		if (west && !east) x = mon.x + margin;
		if (east && !west) x = mon.x + mon.width - int.max(w, 0) - margin;
		if (north && !south) y = mon.y + margin_y;
		if (south && !north) y = mon.y + mon.height - int.max(h, 0) - margin_y;
		if (edge != "") {
			x = mon.x + margin;
			y = mon.y + margin;
			if (edge == "top" || edge == "bottom") w = int.min(w, mon.width - 2 * margin);
			else h = int.min(h, mon.height - 2 * margin);
			if (edge == "bottom") y = mon.y + mon.height - h - margin;
			if (edge == "right") x = mon.x + mon.width - w - margin;
			if (w < mon.width && (edge == "top" || edge == "bottom")) x = mon.x + (mon.width - w) / 2;
			if (h < mon.height && (edge == "left" || edge == "right")) y = mon.y + (mon.height - h) / 2;
		}
		// the whole monitor: no placement, no floating, no docking
		bool full = this.get_key("fullscreen") == "on" && edge == "";
		if (full) {
			x = mon.x;
			y = mon.y;
			w = mon.width;
			h = mon.height;
		}
		if (w > 0) {
			var first = this.screen == null ? null : this.screen.shown_view();
			if (first != null) first.prepare_width(w);
			this.set_default_size(w, h);
		}
		if (this.get_key("opacity") != "") this.opacity = double.parse(this.get_key("opacity")).clamp(0.05, 1);
		if (this.get_key("modal") == "on") this.modal = true;

		if (!this.bind_layer(edge, margin)) {
			((Gtk.Widget) this).realize();
			if (X11.is_x11()) {
				string pos = this.get_key("pos");
				if (pos == "cursor") {
					int cx, cy;
					X11.cursor_pos(out cx, out cy);
					x = cx.clamp(mon.x, mon.x + mon.width - int.max(w, 1));
					y = cy.clamp(mon.y, mon.y + mon.height - int.max(h, 1));
				} else if (pos.contains(",")) {
					var p = pos.split(",");
					x = int.parse(p[0]);
					y = int.parse(p[1]);
				}
				if (edge != "") {
					X11.dock(this, edge, mon, x, y, w, h, margin, this.scale_factor);
				} else if (this.floats() || pos != "") {
					if (w > 0) {
						X11.prepare_float(this, w, h, x, y);
						if (pos != "" || this.get_key("place") != "") X11.place_on_map(this, w, h, x, y);
					}
				}
			} else if (edge != "" || this.get_key("pos") != "") {
				this.report("this desktop does not let windows be docked or placed");
			}
		}
		if (full && !this.layered_now()) this.fullscreen();
		this.present();
		if (X11.is_x11() && w > 0 && edge == "" && this.floats() &&
		    (this.term == null || this.popup() || this.get_key("place") != "")) {
			int fx = x, fy = y;
			// where each side asked for must end up, the manager's border included
			int left = mon.x + margin, top = mon.y + margin_y;
			int right = mon.x + mon.width - margin, bottom = mon.y + mon.height - margin_y;
			bool at_cursor = this.get_key("pos") == "cursor";
			Timeout.add(30, () => {
				X11.move(this, fx, fy);
				if (!at_cursor && this.get_key("place") == "") return false;
				Timeout.add(60, () => {
					X11.keep_inside(this, ref fx, ref fy, left, top, right, bottom,
						at_cursor || (west && !east), at_cursor || (north && !south),
						at_cursor || (east && !west), at_cursor || (south && !north),
						!at_cursor, this.scale_factor);
					return false;
				});
				return false;
			});
		}
		// (a program can open its window many times)
		if (!this.watching_focus) this.notify["is-active"].connect(this.active_changed);
		this.watching_focus = true;
		var v = this.screen == null ? null : this.screen.shown_view();
		if (v != null) v.focus_view();
	}

	// a layer surface has no full screen state: it is sized to the monitor
	private bool layered_now() {
#if LAYER_SHELL
		return this.layered;
#else
		return false;
#endif
	}

	private void places(out bool north, out bool south, out bool east, out bool west) {
		string p = this.get_key("place").down();
		north = p.contains("north");
		south = p.contains("south");
		east = p.contains("east");
		west = p.contains("west");
	}

	// Wayland layer-shell, when built in and the compositor has it. Docked,
	// positioned and floating windows use it; float=off stays a normal window.
	private bool bind_layer(string edge, int margin) {
#if LAYER_SHELL
		if (X11.is_x11() || !layer_supported()) return false;
		bool floating = this.floats();
		if (edge == "" && !floating && this.get_key("pos") == "" && this.get_key("place") == "") return false;
		if (!this.layered) Layer.init(this);   // exec shows the same window again
		var mon = this.gdk_monitor(this.get_key("monitor"));
		if (mon != null) Layer.monitor(this, mon);
		if (edge != "") {
			// a percentage below 100 stays a centred block
			var p = this.get_key("size").split("x");
			string along = p.length == 2 ? p[edge == "left" || edge == "right" ? 1 : 0] : "100%";
			Layer.dock(this, edge, margin, along == "100%");
		} else {
			bool hold = this.term == null && this.get_key("unfocus", "close") == "close";
			Layer.overlay(this, hold);
			if (hold) this.add_backdrop(mon);
			this.layer_place(margin);
		}
		this.layered = true;
		return true;
#else
		return false;
#endif
	}

#if LAYER_SHELL
	private void add_backdrop(Gdk.Monitor? mon) {
		if (this.backdrop == null) {
			var sheet = new Gtk.Window();
			sheet.add_css_class("backdrop");
			Layer.backdrop(sheet);
			if (mon != null) Layer.monitor(sheet, mon);
			var click = new Gtk.GestureClick();
			click.button = 0;
			// (on release: hiding the sheet in mid-click upsets GTK)
			click.released.connect(() => {
				if (!this.quitting && this.get_visible()) this.user_closed();
			});
			((Gtk.Widget) sheet).add_controller(click);
			this.backdrop = sheet;
			this.notify["visible"].connect(() => this.backdrop.visible = this.visible);
		}
		this.backdrop.present();
	}

	// a drag out of a menu must be able to drop on what the sheet covers
	public void dragging(bool on) {
		if (this.backdrop != null) this.backdrop.visible = !on && this.visible;
	}

	private void layer_place(int margin) {
		string pos = this.get_key("pos");
		if (pos.contains(",")) {
			var p = pos.split(",");
			Layer.at(this, int.parse(p[0]), int.parse(p[1]));
			return;
		}
		// pos=cursor stays centred: Wayland does not tell where the pointer is
		bool north, south, east, west;
		this.places(out north, out south, out east, out west);
		Layer.place(this, north && !south, south && !north, east && !west, west && !east, margin);
	}

	// by number or connector name; null lets the compositor choose
	private Gdk.Monitor? gdk_monitor(string which) {
		if (which == "") return null;
		var list = this.get_display().get_monitors();
		for (uint i = 0; i < list.get_n_items(); i++) {
			var m = (Gdk.Monitor) list.get_item(i);
			if (which == i.to_string() || which == m.connector) return m;
		}
		return null;
	}
#endif

#if LAYER_SHELL
	private bool layered = false;
	private Gtk.Window? backdrop = null;
#endif

	private void report(string msg) {
		if (this.screen != null) this.screen.report_error(msg);
		else stderr.printf("ntrm: %s\n", msg);
	}

	private void active_changed() {
		if (this.is_active) {
			this.was_active = true;
			return;
		}
		if (!this.was_active || (this.term != null && !this.popup()) || this.docked()) return;
		if (this.get_key("unfocus", "close") != "close") return;
		if (this.screen != null && this.screen.shown_view() != null && this.screen.shown_view().layout_name() == "bar") return;
		// Focus gone to another window is a click elsewhere: close at once.
		// Popups, drags and key grabs take it for a moment, so otherwise wait.
		Timeout.add(30, () => {
			if (X11.focus_left(this)) this.close_unfocused();
			else Timeout.add(220, () => {
				this.close_unfocused();
				return false;
			});
			return false;
		});
	}

	private void close_unfocused() {
		if (get_monotonic_time() - Clip.borrowed < TimeSpan.SECOND) return;
		if (!this.is_active && !this.quitting && this.get_visible() && !this.has_popup(this)) this.user_closed();
	}

	private bool has_popup(Gtk.Widget w) {
		if (w is Gtk.Popover && w.get_mapped()) return true;
		for (var c = w.get_first_child(); c != null; c = c.get_next_sibling()) if (this.has_popup(c)) return true;
		return false;
	}

	private void user_closed() {
		if (this.term != null) {
			this.quit(0);
			return;
		}
		var v = this.screen.shown_view();
		if (v != null && v.leaving) return;
		if (v != null) {
			var e = new Event("abort").key("view", v.view_name);
			this.send_event(e);
		}
		this.send_event(new Event("closed"));
		this.session.dismissed();
		if (this.inv.kind == Kind.EXEC) this.hide_frame();
	}

	private void hide_frame() {
		this.screen.close_all();
		this.visible = false;
		this.shown = false;
		this.was_active = false;
	}

	public void send_event(Event e) {
		if (this.session != null) this.session.event(e);
	}

	public void emptied() {
		if (this.inv.kind == Kind.EXEC) {
			// stays until the program ends: it may ask again
			this.visible = false;
			this.shown = false;
			this.was_active = false;
		} else {
			// after the events of this moment are handled
			Idle.add(() => {
				this.session.empty();
				return false;
			});
		}
	}

	public void dismissed() {
		Idle.add(() => {
			this.session.dismissed();
			return false;
		});
	}

	public void window_cmd(Cmd c) {
		c.kv.foreach((k, v) => {
			this.frame[k] = v;
			if (k == "title") this.title = v;
			if (k == "class") {
				Environment.set_prgname(v);
				this.set_wm_class(v);
			}
			if (k == "opacity") this.opacity = double.parse(v).clamp(0.05, 1);
			if (k == "dock" && this.docked()) this.add_css_class("bar");
			if (k == "solid" && this.shown) this.set_surface();
			if (k == "radius" && this.shown) this.set_corners();
		});
		if (c.has("fg") || c.has("bg")) this.tint();
		if (c.has("css") || c.has("nb") || c.has("nf") || c.has("sb") || c.has("sf")) this.style();
		if (this.shown && c.has("fullscreen") && !this.layered_now()) {
			if (c.get("fullscreen") == "on") this.fullscreen();
			else this.unfullscreen();
		}
		if (this.shown && (c.has("size") || c.has("pos"))) {
			var mon = X11.monitor(this.get_key("monitor"));
			int w, h;
			this.geometry(mon, out w, out h);
			if (w > 0) this.set_default_size(w, h);
#if LAYER_SHELL
			if (this.layered && !this.docked() && c.has("pos")) this.layer_place(int.parse(this.get_key("margin", "0")));
#endif
		}
	}

	private Gtk.CssProvider? colors = null;
	private string tinted = "";

	// `fg=' and `bg=': the window's default colors, over any style sheet. Only
	// checked color values reach the CSS
	private void tint() {
		var css = new StringBuilder();
		string bg = this.get_key("bg"), fg = this.get_key("fg");
		if (css_color(bg)) css.append_printf("window.ntrm.tint.background { background-color: %s; }\n", bg);
		// labels and symbolic icons take their color from the window
		if (css_color(fg)) css.append_printf("window.ntrm.tint, window.ntrm.tint label, window.ntrm.tint image { color: %s; }\n", fg);
		css.prepend(Theme.own_colors(css_color(bg) ? bg : "", css_color(fg) ? fg : ""));
		if (css.str == this.tinted) return;
		this.tinted = css.str;
		if (this.colors == null) {
			this.colors = new Gtk.CssProvider();
			css_add_provider(Gdk.Display.get_default(), this.colors, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 2);
			this.add_css_class("tint");
		}
		this.colors.load_from_string(css.str);
		Theme.now().refresh();
	}

	private Gtk.CssProvider? styles = null;

	// `css=' and dmenu's `nb= nf= sb= sf=', over everything else. The colors
	// come after the CSS, so they win over it
	private void style() {
		var css = new StringBuilder();
		string own = this.get_key("css");
		if (own != "") {
			string text = own;
			if (FileUtils.test(own, FileTest.IS_REGULAR)) {
				try {
					FileUtils.get_contents(own, out text);
				} catch (FileError e) {
					stderr.printf("ntrm: %s\n", e.message);
					text = "";
				}
			}
			// a background for the window is seen behind its items
			if (text.contains("background")) css.append(Theme.CLEAR);
			css.append(text).append_c('\n');
		}
		string nb = this.style_color("nb"), nf = this.style_color("nf");
		string sb = this.style_color("sb"), sf = this.style_color("sf");
		css.append(Theme.own_colors(nb, nf, sb, sf)).append(item_colors(nb, nf, sb, sf));
		if (this.styles == null) {
			this.styles = new Gtk.CssProvider();
			this.styles.parsing_error.connect((section, e) => stderr.printf("ntrm: css: %s\n", e.message));
			css_add_provider(Gdk.Display.get_default(), this.styles, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 3);
		}
		this.styles.load_from_string(css.str);
		Theme.now().refresh();
	}

	// a color goes into CSS as it is, so only what a CSS color needs
	private string style_color(string key) {
		string v = this.get_key(key);
		for (int i = 0; i < v.length; i++) {
			if (!v[i].isalnum() && "#(),.% -".index_of_char(v[i]) < 0) {
				stderr.printf("ntrm: ignoring %s: not a color\n", key);
				return "";
			}
		}
		return v;
	}

	private static string item_colors(string nb, string nf, string sb, string sf) {
		string[] sel = {
			"gridview.itemview > child:selected", "listview.itemview > row:selected",
			"columnview.itemview > listview > row:selected", ".side row:selected",
			".dialog row:selected", ".footer .foot.current", "popover.menu button.current"
		};
		var rows = new StringBuilder();
		var inside = new StringBuilder();
		foreach (unowned string s in sel) {
			if (rows.len > 0) {
				rows.append(", ");
				inside.append(", ");
			}
			rows.append("window.ntrm " + s);
			inside.append("window.ntrm %s, window.ntrm %s label, window.ntrm %s image".printf(s, s, s));
		}
		var css = new StringBuilder();
		if (nb != "") css.append("window.ntrm.background, window.ntrm.clear.background, " +
			"window.ntrm.term.clear.background { background-color: " + nb + "; }\n");
		if (nf != "") css.append("window.ntrm, window.ntrm .screen, window.ntrm label, window.ntrm image, " +
			"window.ntrm entry { color: " + nf + "; }\n");
		if (sb != "") css.append(rows.str + " { background-color: " + sb + "; border-color: " + sb + "; }\n" +
			// still only one cursor: the pane or footer with the keyboard
			"window.ntrm .ntview.pane:not(:focus-within) .itemview > :selected, " +
			"window.ntrm .ntview.pane:not(:focus-within) .foot.current, " +
			"window.ntrm .ntview.pane.in-footer .itemview > :selected, " +
			"window.ntrm .in-footer .itemview > :selected { background: none; border-color: transparent; }\n");
		if (sf != "") css.append(inside.str + " { color: " + sf + "; }\n");
		return css.str;
	}

	private void set_wm_class(string name) {
		// X11 takes the class from the program name, set before realizing
		if (this.shown) return;
		x_program_class(Gdk.Display.get_default(), name);
	}

	public void host_close() {
		if (this.inv.kind == Kind.EXEC) this.hide_frame();
		else this.session.empty();
	}

	public bool can_run() { return true; }
	public bool can_clip() { return true; }
	public int depth() { return 0; }

	public void content_shown() {
		if (!this.shown) this.open();
	}

	public void quit(int st) {
		if (this.quitting) return;
		this.quitting = true;
		this.status = st;
		if (this.term != null) this.term.shutdown();
		if (this.screen != null) {
			this.visible = false;
			// let a clipboard or a launched program settle
			this.screen.close_all();
		}
		if (this.session != null) this.session.kill_child();
		this.loop.quit();
	}
}

[CCode (cname = "nt_x_program_class")]
extern void gdk_x11_program_class(Gdk.Display display, string name);

void x_program_class(Gdk.Display display, string name) {
	if (display is Gdk.X11.Display) gdk_x11_program_class(display, name);
}

#if LAYER_SHELL
// (the library warns when the compositor lacks the protocol; that is no fault)
private bool layer_supported() {
	Log.set_default_handler((domain, level, message) => {});
	bool yes = Layer.supported();
	Log.set_default_handler(Log.default_handler);
	return yes;
}
#endif
