// Settings from the `init' file and `:: term', and the style sheet.

class Config : Object {
	public string font = "monospace 12";
	public string[] palette = {};      // empty: one of the two below
	public string background = "";     // "": the theme's
	public string foreground = "";

	private const string[] ON_DARK = {
		"#000000", "#b90101", "#01b901", "#b9b901", "#0101d7", "#b901b9", "#01b9b9", "#cfcfcf",
		"#747474", "#e60101", "#01e601", "#e6e601", "#5454e6", "#e601e6", "#01e6e6", "#e6e6e6"
	};
	// the same colors, dark enough to be read on white
	private const string[] ON_LIGHT = {
		"#1e1e1e", "#b3141c", "#1a7a32", "#8a6100", "#1a4fb8", "#8b2f9b", "#0b7285", "#b4b4b4",
		"#6b6b6b", "#d81b28", "#23913f", "#a87600", "#3271e0", "#ab46bd", "#1389a0", "#e4e4e4"
	};

	// what a terminal is drawn with
	public Gdk.RGBA[] term_colors(out Gdk.RGBA fg, out Gdk.RGBA bg) {
		var t = Theme.now();
		bg = t.bg;
		fg = t.fg;
		if (this.background != "" && bg.parse(this.background) && this.foreground == "" &&
		    Theme.is_dark(bg) != t.dark) fg.parse(Theme.is_dark(bg) ? "#ffffff" : "#000000");
		if (this.foreground != "") fg.parse(this.foreground);
		var names = this.palette.length == 16 ? this.palette : Theme.is_dark(bg) ? ON_DARK : ON_LIGHT;
		var pal = new Gdk.RGBA[16];
		for (int i = 0; i < 16; i++) if (!pal[i].parse(names[i])) pal[i].parse("#808080");
		return pal;
	}
	public string cursor_shape = "block";
	// off, as in gtrm: programs that reorder right-to-left text themselves
	// would have it reordered a second time
	public bool bidi = false;
	public int scrollback = 10000;
	public bool trust_open = false;
	public HashTable<string, string> binds = new HashTable<string, string>(str_hash, str_equal);
	public GenericArray<Cmd> window = new GenericArray<Cmd>();
	public GenericArray<Cmd> sets = new GenericArray<Cmd>();
	public signal void changed();

	// gtrm's FONT_SIZE="Family:size=N" (points)
	public static bool env_font(out string family, out double size) {
		family = "";
		size = 0;
		var p = (Environment.get_variable("FONT_SIZE") ?? "").split(":size=");
		if (p.length != 2 || p[0] == "" || !p[0].validate()) return false;
		family = p[0];
		return double.try_parse(p[1], out size) && size >= 4 && size <= 96;
	}

	construct {
		string family;
		double size;
		if (env_font(out family, out size)) {
			var d = new Pango.FontDescription();
			d.set_family(family);
			d.set_size((int) (size * Pango.SCALE));
			this.font = d.to_string();
		}
	}

	public void apply_term(Cmd c) {
		bool any = false;
		if (c.has("font")) { this.font = c.get("font"); any = true; }
		if (c.has("palette")) {
			var p = c.get("palette").split(" ");
			if (p.length == 16) { this.palette = p; any = true; }
		}
		if (c.has("background") && (c.get("background") == "" || css_color(c.get("background")))) {
			this.background = c.get("background");
			any = true;
		}
		if (c.has("foreground") && (c.get("foreground") == "" || css_color(c.get("foreground")))) {
			this.foreground = c.get("foreground");
			any = true;
		}
		// `cursor' here; `--cursor' on the command line is the view's
		if (c.has("cursor") || c.has("cursor-shape")) { this.cursor_shape = c.get("cursor", c.get("cursor-shape")); any = true; }
		if (c.has("scrollback")) { this.scrollback = int.parse(c.get("scrollback")).clamp(0, 1000000); any = true; }
		if (c.has("bidi")) { this.bidi = c.get("bidi") == "on"; any = true; }
		if (c.has("trust")) { this.trust_open = c.get("trust") == "open"; any = true; }
		if (any) this.changed();
	}

	// $XDG_CONFIG_HOME/ntrm/init, protocol lines; nothing else is read
	public void load() {
		Theme.now().changed.connect(() => this.changed());
		string path = Path.build_filename(Environment.get_user_config_dir(), "ntrm", "init");
		string text;
		try {
			FileUtils.get_contents(path, out text);
		} catch (FileError e) {
			return;
		}
		foreach (var line in text.split("\n")) {
			if (!Lex.is_command(line)) continue;
			string err;
			var c = Lex.command(line, out err);
			if (c == null) {
				stderr.printf("ntrm: %s: %s\n", path, err);
				continue;
			}
			switch (c.name) {
			case "term": this.apply_term(c); break;
			case "window": this.window.add(c); break;
			case "set": this.sets.add(c); break;
			case "bind":
				this.binds[c.arg(0).down()] = c.arg(1) + (c.args.length > 2 ? " " + c.arg(2) : "");
				break;
			default: stderr.printf("ntrm: %s: %s is not for the init file\n", path, c.name); break;
			}
		}
	}

	public static void load_css() {
		var display = Gdk.Display.get_default();
		var base_css = new Gtk.CssProvider();
		base_css.load_from_string(CSS);
		css_add_provider(display, base_css, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
		Theme.now();   // its own rules for us come next
		string family;
		double size;
		if (env_font(out family, out size)) {
			var fc = new Gtk.CssProvider();
			var buf = new char[double.DTOSTR_BUF_SIZE];
			fc.load_from_string("window.ntrm { font-family: \"%s\"; font-size: %spt; }".printf(
				family.replace("\\", "").replace("\"", "").replace("\n", ""), size.to_str(buf)));
			css_add_provider(display, fc, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
		}
		// where the pointer moves the cursor, it has no mark of its own, whatever
		// the theme says
		var one = new Gtk.CssProvider();
		one.load_from_string("""
			.single .itemview > row:hover:not(:selected), .single .itemview > child:hover:not(:selected),
			.single .foot:not(.current) button:hover, list.single > row:hover:not(:selected),
			window.ntrm .ntview.pane:not(:focus-within) .foot.current, window.ntrm popover.menu button:hover:not(.current) { background: none; box-shadow: none; }
		""");
		css_add_provider(display, one, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
		string user = Path.build_filename(Environment.get_user_config_dir(), "ntrm", "style.css");
		if (FileUtils.test(user, FileTest.EXISTS)) {
			var p = new Gtk.CssProvider();
			p.load_from_path(user);
			css_add_provider(display, p, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1);
		}
	}
}

[CCode (cname = "gtk_style_context_add_provider_for_display", cheader_filename = "gtk/gtk.h")]
extern void css_add_provider(Gdk.Display display, Gtk.StyleProvider provider, uint priority);
