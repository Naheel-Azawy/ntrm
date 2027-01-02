// The theme of the system: GTK applies it to the widgets by itself. What is
// done here is the rest: the terminal's colors, colors for ANSI sequences that
// can be read on them, an ntrm.css the theme may bring, and changes while we run.

[CCode (cname = "nt_theme_color")]
extern bool theme_color(string name, out Gdk.RGBA color);
[CCode (cname = "nt_prefer_dark")]
extern void prefer_dark(int dark);

class Theme : Object {
	private static Theme? one = null;

	public Gdk.RGBA fg = {};   // text and background of views
	public Gdk.RGBA bg = {};
	public Gdk.RGBA picked_fg = {};   // text on what is selected
	public bool dark = true;
	public Gdk.RGBA mark = {};   // a line to be seen: of the color of what is selected, if that can be
	public bool plain_selected = false;   // the colors of text do not show on it
	public signal void changed();

	private Gtk.CssProvider? extra = null;
	private GLib.Settings? desktop = null;
	private uint soon = 0;

	public static Theme now() {
		if (one == null) one = new Theme();
		return one;
	}

	public static bool is_dark(Gdk.RGBA c) {
		return 0.299 * c.red + 0.587 * c.green + 0.114 * c.blue < 0.5;
	}

	// as WCAG has it: 1 to 21
	private static double contrast(Gdk.RGBA a, Gdk.RGBA b) {
		double x = light(a) + 0.05, y = light(b) + 0.05;
		return x > y ? x / y : y / x;
	}

	private static double light(Gdk.RGBA c) {
		return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue);
	}

	private static double linear(double v) {
		return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
	}

	private Theme() {
		var s = Gtk.Settings.get_default();
		// GTK before 4.20 does not look at the desktop's light or dark setting
		if (Gtk.check_version(4, 20, 0) != null) this.follow_desktop();
		this.read();
		if (s == null) return;
		s.notify["gtk-theme-name"].connect(() => this.again());
		s.notify["gtk-application-prefer-dark-theme"].connect(() => this.again());
		if (((ObjectClass) typeof(Gtk.Settings).class_ref()).find_property("gtk-interface-color-scheme") != null)
			s.notify["gtk-interface-color-scheme"].connect(() => this.again());
	}

	// org.gnome.desktop.interface color-scheme, where the desktop has it. Its
	// default says nothing: then GTK's own setting (settings.ini) stands
	private void follow_desktop() {
		const string ID = "org.gnome.desktop.interface";
		var all = SettingsSchemaSource.get_default();
		var schema = all == null ? null : all.lookup(ID, true);
		if (schema == null || !schema.has_key("color-scheme")) return;
		this.desktop = new GLib.Settings(ID);
		this.apply_scheme(false);
		this.desktop.changed["color-scheme"].connect(() => this.apply_scheme(true));
	}

	private void apply_scheme(bool live) {
		string v = this.desktop.get_string("color-scheme");
		if (v == "prefer-dark") prefer_dark(1);
		else if (v == "prefer-light" || live) prefer_dark(0);
	}

	// colors a window was given take the place of the theme's
	public void refresh() {
		this.read();
		this.changed();
	}

	// the theme's names for them, so that all that uses these follows; and
	// lists and entries have no background of their own
	public static string own_colors(string bg, string fg, string sel_bg = "", string sel_fg = "") {
		var css = new StringBuilder();
		string[] names = { "bg_color", bg, "base_color", bg, "fg_color", fg, "text_color", fg,
			"selected_bg_color", sel_bg, "selected_fg_color", sel_fg };
		for (int i = 0; i < names.length; i += 2)
			if (names[i + 1] != "") css.append_printf("@define-color theme_%s %s;\n", names[i], names[i + 1]);
		if (bg != "") css.append(CLEAR).append("window.ntrm popover > contents, window.ntrm popover > arrow, " +
			"window.ntrm popover entry { background: @theme_bg_color; color: @theme_fg_color; }\n" +
			"window.ntrm popover text { background: none; color: inherit; }\n");
		return css.str;
	}

	public const string CLEAR = "window.ntrm .itemview, window.ntrm .itemview > listview, " +
		"window.ntrm entry.search { background-color: transparent; background-image: none; color: inherit; }\n" +
		"window.ntrm .dialog button:not(.suggested-action):not(.destructive) " +
		"{ background: alpha(currentColor, 0.12); border-color: alpha(currentColor, 0.25); }\n";

	// once the widgets have the new theme
	private void again() {
		if (this.soon != 0) return;
		this.soon = Idle.add(() => {
			this.soon = 0;
			this.read();
			this.changed();
			return false;
		});
	}

	private void read() {
		this.load_extra();
		if (!theme_color("theme_base_color", out this.bg) && !theme_color("view_bg_color", out this.bg) &&
		    !theme_color("theme_bg_color", out this.bg)) this.bg.parse("#000000");
		this.bg.alpha = 1;
		if (!theme_color("theme_text_color", out this.fg) && !theme_color("view_fg_color", out this.fg) &&
		    !theme_color("theme_fg_color", out this.fg)) this.fg.parse(is_dark(this.bg) ? "#ffffff" : "#000000");
		this.fg.alpha = 1;
		this.dark = is_dark(this.bg);
		ansi_on_light = !this.dark;
		if (!theme_color("theme_selected_fg_color", out this.picked_fg)) this.picked_fg = this.fg;
		// blue is what names of folders have, and most themes the cursor
		Gdk.RGBA sel, blue = {};
		blue.parse(this.dark ? ANSI_BASE16[4] : ANSI_LIGHT16[4]);
		this.mark = this.fg;
		if (!theme_color("theme_selected_bg_color", out sel)) this.plain_selected = false;
		else {
			this.plain_selected = contrast(sel, blue) < 3;
			if (contrast(sel, this.bg) >= 3) this.mark = sel;
		}
	}

	// NAME/gtk-4.0/ntrm.css, over our own style sheet and under the user's
	private void load_extra() {
		string name = "";
		unowned string? forced = Environment.get_variable("GTK_THEME");
		var s = Gtk.Settings.get_default();
		if (forced != null && forced != "") name = forced;
		else if (s != null && s.gtk_theme_name != null) name = s.gtk_theme_name;
		int variant = name.index_of_char(':');   // NAME:dark
		if (variant >= 0) name = name.substring(0, variant);
		string css = "";
		if (name != "" && !name.contains("/") && !name.has_prefix(".")) {
			string[] roots = { Path.build_filename(Environment.get_user_data_dir(), "themes"),
				Path.build_filename(Environment.get_home_dir(), ".themes") };
			foreach (unowned string d in Environment.get_system_data_dirs()) roots += Path.build_filename(d, "themes");
			foreach (unowned string d in roots) {
				string f = Path.build_filename(d, name, "gtk-4.0", "ntrm.css");
				if (!FileUtils.test(f, FileTest.IS_REGULAR)) continue;
				css = f;
				break;
			}
		}
		if (css == "" && this.extra == null) return;
		if (this.extra == null) {
			this.extra = new Gtk.CssProvider();
			this.extra.parsing_error.connect((section, e) => stderr.printf("ntrm: theme: %s\n", e.message));
			css_add_provider(Gdk.Display.get_default(), this.extra, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
		}
		if (css != "") this.extra.load_from_path(css);
		else this.extra.load_from_string("");
	}
}
