// `:: source': items from applications, a directory, a file or the open
// windows.

class Sources : Object {
	private unowned View view;
	private FileMonitor? monitor = null;
	private uint reload_id = 0;
	private uint follow_id = 0;
	private int64 follow_pos = 0;
	private StringBuilder partial = new StringBuilder();

	public Sources(View view) {
		this.view = view;
	}

	public void stop() {
		if (this.monitor != null) this.monitor.cancel();
		if (this.reload_id != 0) Source.remove(this.reload_id);
		if (this.follow_id != 0) Source.remove(this.follow_id);
		this.reload_id = this.follow_id = 0;
		this.monitor = null;
	}

	public void start(Cmd c) {
		string what = c.arg(0);
		bool hidden = false, watch = false, follow = false;
		for (int i = 1; i < c.args.length; i++) {
			if (c.args[i] == "hidden") hidden = true;
			if (c.args[i] == "watch") watch = true;
			if (c.args[i] == "follow") follow = true;
		}
		hidden = hidden || c.has("hidden");
		watch = watch || c.has("watch");
		follow = follow || c.has("follow");
		this.stop();
		switch (what) {
		case "apps":
			// `source apps [recent=N]': with N, a launcher that shows the N
			// used lately until something is typed
			this.apps(int.parse(c.get("recent", "0")).clamp(0, 50));
			// `power=search': found by typing, without being a launcher
			this.power(c.has("recent") || c.get("power") == "search" ? "search" : "");
			break;
		case "power":
			this.power("");
			break;
		case "settings":
			this.settings();
			break;
		case "places":
			this.places(int.parse(c.get("bookmarks", "5")).clamp(0, 20));
			break;
		case "dir":
			string path = c.arg(1, ".");
			if (!Path.is_absolute(path)) path = File.new_for_path(path).get_path();
			this.view.source_dir = path;
			this.dir(path, hidden);
			if (watch) this.watch(path, () => {
				this.view.clear();
				this.dir(path, hidden);
			});
			break;
		case "file":
			this.follow_pos = 0;
			string file = c.arg(1);
			this.read_more(file);
			if (follow) this.follow_id = Timeout.add(400, () => {
				this.read_more(file);
				return true;
			});
			else this.flush_partial();
			break;
		case "windows":
			if (!X11.windows(this.view) && !wayland_windows(this.view)) this.view.screen.report_error("this desktop does not list its windows");
			break;
		default:
			this.view.screen.report_error("unknown source " + what);
			break;
		}
	}

	private delegate void Reload();

	private void watch(string path, owned Reload f) {
		try {
			this.monitor = File.new_for_path(path).monitor_directory(FileMonitorFlags.WATCH_MOVES);
		} catch (Error e) {
			return;
		}
		Reload reload = (owned) f;
		this.monitor.changed.connect(() => {
			if (this.reload_id != 0) return;
			this.reload_id = Timeout.add(200, () => {
				this.reload_id = 0;
				reload();
				return false;
			});
		});
	}

	// names with a newline are shown and reported as \n
	private void dir(string path, bool hidden) {
		var names = new GenericArray<string>();
		var dirs = new HashTable<string, bool>(str_hash, str_equal);
		try {
			var en = File.new_for_path(path).enumerate_children("standard::name,standard::type", FileQueryInfoFlags.NONE);
			FileInfo? fi;
			while ((fi = en.next_file()) != null && names.length < Limit.ITEMS) {
				string n = fi.get_name();
				if (!hidden && n.has_prefix(".")) continue;
				names.add(n);
				if (fi.get_file_type() == FileType.DIRECTORY) dirs[n] = true;
			}
		} catch (Error e) {
			this.view.note(e.message, true);
			return;
		}
		names.sort_with_data((a, b) => {
			bool x = dirs.contains(a), y = dirs.contains(b);
			if (x != y) return x ? -1 : 1;
			return strcmp(a.make_valid().casefold().collate_key_for_filename(), b.make_valid().casefold().collate_key_for_filename());
		});
		foreach (unowned string n in names.data) {
			var it = new Item();
			// a name need not be UTF-8: show a valid copy, report the bytes
			string shown = Lex.sub(n, "\n", "\\n");
			it.text = shown.make_valid();
			if (it.text != n) it.value = shown;
			it.id = "";
			this.view.add_item(it);
		}
		this.view.refresh_soon();
	}

	// a command line quoted word by word, for `run'
	private static string command(string[] words) {
		var r = new StringBuilder();
		foreach (unowned string w in words) r.append(Lex.quote(w)).append_c(' ');
		return r.str;
	}

	private static List<AppInfo> known;

	private void apps(int recent) {
		// the start menu asks twice in one go: read the desktop files once
		if (known.length() == 0) {
			known = AppInfo.get_all();
			known.sort((a, b) => strcmp(a.get_display_name().casefold(), b.get_display_name().casefold()));
			Idle.add(() => {
				known = new List<AppInfo>();
				return false;
			});
		}
		var hidden = this.blacklist();
		string query = package_tool("QUERY", "pacman -Qo").strip();
		bool packages = query != "" && Environment.find_program_in_path(query.split(" ")[0]) != null;
		var found = new GenericArray<Item>();
		var kinds = new HashTable<Item, string>(direct_hash, direct_equal);
		foreach (var app in known) {
			if (!app.should_show() || hidden.contains(app.get_display_name())) continue;
			string? line = app.get_commandline();
			if (line == null) continue;
			var argv = new StringBuilder();
			var entry = app as DesktopAppInfo;
			if (entry != null && entry.get_boolean("Terminal")) argv.append(in_terminal());
			try {
				string[] words;
				Shell.parse_argv(line, out words);
				foreach (var w in words) {
					// field codes stand for files we do not have
					if (w.length == 2 && w[0] == '%') continue;
					argv.append(Lex.quote(Lex.sub(w, "%%", "%"))).append_c(' ');
				}
			} catch (ShellError e) {
				continue;
			}
			var it = new Item();
			it.text = app.get_display_name();
			it.id = "";
			it.tip = app.get_description() ?? "";
			it.run = argv.str;
			var icon = app.get_icon();
			if (icon is ThemedIcon) it.icon = string.joinv(",", ((ThemedIcon) icon).get_names());
			else if (icon is FileIcon) it.icon = ((FileIcon) icon).file.get_path();
			else it.icon = "application-x-executable";
			it.data = "";
			if (entry != null && entry.get_filename() != null) it.data = entry.get_filename();
			if (it.data != "") it.menu = packages ? "ntrm.app-pkg" : "ntrm.app";
			found.add(it);
			if (entry != null) kinds[it] = entry.get_categories() ?? "";
		}
		this.app_menus();
		if (recent > 0) this.recent(found, kinds, recent);
		foreach (unowned Item it in found.data) {
			if (recent > 0) it.when = "search";
			this.view.add_item(it);
		}
	}

	// the applications used lately, then ones a desktop is usually asked for
	private void recent(GenericArray<Item> all, HashTable<Item, string> kinds, int count) {
		var pick = new GenericArray<Item>();
		foreach (var key in History.top("apps")) {
			foreach (unowned Item it in all.data) {
				if (pick.length < count && it.data == key && !pick.find(it)) pick.add(it);
			}
		}
		const string[] USUAL = { "TerminalEmulator", "FileManager", "WebBrowser", "TextEditor", "Settings", "" };
		foreach (unowned string kind in USUAL) {
			foreach (unowned Item it in all.data) {
				if (pick.length >= count) break;
				if (pick.find(it)) continue;
				// (in two steps: valac frees a `??' temporary too early)
				unowned string? of = kinds[it];
				if (kind != "" && (of == null || !(kind in of.split(";")))) continue;
				pick.add(it);
				if (kind != "") break;
			}
		}
		foreach (unowned Item from in pick.data) {
			var it = new Item();
			it.text = from.text;
			it.id = "";
			it.tip = from.tip;
			it.run = from.run;
			it.icon = from.icon;
			it.data = from.data;
			it.menu = from.menu;
			it.when = "idle";
			this.view.add_item(it);
		}
	}

	// the first of these variables that is set (a chain of `??' over these
	// calls is miscompiled by some versions of valac)
	private static unowned string? env_first(string[] names) {
		foreach (unowned string n in names) {
			unowned string? v = Environment.get_variable(n);
			if (v != null) return v;
		}
		return null;
	}

	private static string package_tool(string what, string def) {
		return env_first({ "NTRM_PKG_" + what + "_CMD", "GMENU_PKG_" + what + "_CMD" }) ?? def;
	}

	private static string editor() {
		unowned string? e = env_first({ "NTRM_EDITOR", "GMENU_EDITOR", "EDITOR" });
		if (e != null && e != "") return e;
		foreach (unowned string name in new string[] { "micro", "nano", "emacs", "nvim", "vim" })
			if (Environment.find_program_in_path(name) != null) return name;
		return "vi";
	}

	// The context menu of an application, as gmenu has it. The file and the
	// name reach the commands as arguments, never as part of a script.
	private void app_menus() {
		string self = Runtime.client_path();
		string hidden = Path.build_filename(Environment.get_user_data_dir(), "applications", "blacklist");
		var lines = new GenericArray<string>();
		lines.add("open\tDesktop file location\trun=" + Lex.quote(command({ "sh", "-c",
			"exec xdg-open \"$(dirname -- \"$1\")\"", "sh", "{data}" })));
		string[] edit = { self, "term", "-e" };
		foreach (var w in editor().split(" ")) if (w != "") edit += w;
		edit += "{data}";
		lines.add("edit\tEdit desktop file\trun=" + Lex.quote(command(edit)));
		lines.add("hide\tHide\tdo=remove-item run=" + Lex.quote(command({ "sh", "-c",
			"mkdir -p -- \"$(dirname -- \"$2\")\" && printf '%s\\n' \"$1\" >>\"$2\"", "sh", "{}", hidden })));
		this.view.screen.menus["ntrm.app"] = lines;

		var more = new GenericArray<string>();
		foreach (unowned string l in lines.data) more.add(l);
		more.add("-");
		// the owner is checked to be a plain package name before it is used
		const string REMOVE = "o=$($1 \"$3\") || o=; p=${o##*\" is owned by \"}; p=${p%% *}\n" +
			"case $p in ''|-*|*[!A-Za-z0-9@._+-]*) echo \"No package owns $3\" ;; " +
			"*) echo \"$2 $p\"; $2 \"$p\" ;; esac\n" +
			"echo; echo 'Press enter to close'; read -r _";
		more.add("uninstall\tUninstall\tconfirm=\"Uninstall this application\" run=" + Lex.quote(command({
			self, "term", "-e", "sh", "-c", REMOVE, "sh",
			package_tool("QUERY", "pacman -Qo"), package_tool("UNINSTALL", "sudo pacman -R"), "{data}" })));
		this.view.screen.menus["ntrm.app-pkg"] = more;
	}

	// names to leave out, one a line (the file gmenu uses)
	private GenericSet<string> blacklist() {
		var set = new GenericSet<string>(str_hash, str_equal);
		string text;
		try {
			FileUtils.get_contents(Path.build_filename(Environment.get_user_data_dir(), "applications", "blacklist"), out text);
		} catch (FileError e) {
			return set;
		}
		foreach (var line in text.split("\n")) set.add(line.strip());
		return set;
	}

	// this program as a terminal, for applications that need one
	private static string in_terminal() {
		return Lex.quote(Runtime.client_path()) + " term -e ";
	}

	// Each action has a command, overridden by NTRM_POWER_X_CMD (gmenu's
	// GMENU_POWER_X_CMD works too); one without its program is left out.
	private delegate void Action(string name, string cmd, string icon, bool confirm);

	private void actions(Action add) {
		const string[] ACTIONS = {
			"Sleep",     "SLEEP",     "systemctl suspend",   "power-sleep,system-suspend",        "",
			"Shutdown",  "SHUTDOWN",  "systemctl poweroff",  "power-shutdown,system-shutdown",    "on",
			"Restart",   "RESTART",   "systemctl reboot",    "power-restart,system-reboot",       "on",
			"Hibernate", "HIBERNATE", "systemctl hibernate", "power-hibernate,system-hibernate",  "on",
			"Logout",    "LOGOUT",    "ndg wm end",          "power-logout,system-log-out",       "on",
			"Lock",      "LOCK",      "ndg lockscreen",      "power-lock,system-lock-screen",     "",
		};
		for (int i = 0; i < ACTIONS.length; i += 5) {
			string? cmd = Environment.get_variable("NTRM_POWER_" + ACTIONS[i + 1] + "_CMD") ??
				Environment.get_variable("GMENU_POWER_" + ACTIONS[i + 1] + "_CMD");
			if (cmd == null) {
				cmd = ACTIONS[i + 2];
				if (Environment.find_program_in_path(cmd.split(" ")[0]) == null) continue;
			}
			if (cmd == "") continue;   // set to nothing: the action is left out
			add(ACTIONS[i], cmd, ACTIONS[i + 3], ACTIONS[i + 4] == "on");
		}
	}

	private void power(string when) {
		this.actions((name, cmd, icon, confirm) => {
			var it = new Item();
			it.text = name;
			it.id = "";
			it.run = cmd;
			it.icon = icon;
			it.confirm = confirm ? "on" : "";
			it.when = when;
			this.view.add_item(it);
		});
	}

	// The settings programs that are installed, and ntrm's own two files
	private void settings() {
		const string[] TOOLS = {
			"System",    "gnome-control-center",    "preferences-system",
			"System",    "xfce4-settings-manager",  "preferences-system",
			"System",    "systemsettings",          "preferences-system",
			"Network",   "nm-connection-editor",    "preferences-system-network,network-wired,network-workgroup",
			"Hotspot",   "wihotspot-gui",           "wihotspot,network-wireless-hotspot,network-wireless",
			"Bluetooth", "blueman-manager",         "blueman,bluetooth,bluetooth-active",
			"Displays",  "arandr",                  "video-display,preferences-desktop-display",
			"Displays",  "wdisplays",               "video-display,preferences-desktop-display",
			"Audio",     "pavucontrol",             "multimedia-volume-control,audio-headset",
			"Printers",  "system-config-printer",   "printer",
			"GTK",       "lxappearance",            "preferences-desktop-theme",
			"GTK",       "nwg-look",                "preferences-desktop-theme",
			"Qt",        "qt6ct",                   "preferences-desktop-theme",
			"Qt",        "qt5ct",                   "preferences-desktop-theme",
		};
		var had = new GenericSet<string>(str_hash, str_equal);
		for (int i = 0; i < TOOLS.length; i += 3) {
			if (had.contains(TOOLS[i]) || Environment.find_program_in_path(TOOLS[i + 1]) == null) continue;
			had.add(TOOLS[i]);
			this.setting(TOOLS[i], TOOLS[i + 1], TOOLS[i + 2] + ",preferences-system,preferences-system-symbolic");
		}
		string dir = Path.build_filename(Environment.get_user_config_dir(), "ntrm");
		const string[] FILES = { "ntrm options", "init", "preferences-other", "ntrm style", "style.css", "applications-graphics" };
		for (int i = 0; i < FILES.length; i += 3) {
			string[] edit = { Runtime.client_path(), "term", "-e", "sh", "-c",
				"mkdir -p -- \"$1\" && shift && exec \"$@\"", "sh", dir };
			foreach (var w in editor().split(" ")) if (w != "") edit += w;
			edit += Path.build_filename(dir, FILES[i + 1]);
			this.setting(FILES[i], command(edit), FILES[i + 2]);
		}
	}

	private void setting(string name, string run, string icon) {
		var it = new Item();
		it.text = name;
		it.id = "";
		it.run = run;
		it.icon = icon;
		this.view.add_item(it);
	}

	// The right side of the start menu: a few places, then settings, a new
	// terminal and, at the very bottom, Lock with the other power actions.
	private void places(int most) {
		var seen = new GenericSet<string>(str_hash, str_equal);
		int n = 0;
		string home = Environment.get_home_dir();
		string? files = Environment.get_variable("NTRM_FILES_CMD");
		if (files == null) {
			files = Environment.find_program_in_path("fmz") != null ?
				"env FMZ_NTRM=" + Lex.quote(Runtime.client_path()) + " fmz --menu ntrm {}" : "xdg-open {}";
		}
		foreach (var line in bookmarks()) {
			var p = line.split("\t", 2);
			string dir = p[p.length - 1];
			if (n >= most) break;
			if (!dir.has_prefix("/") || seen.contains(dir) || !FileUtils.test(dir, FileTest.IS_DIR)) continue;
			seen.add(dir);
			var it = new Item();
			string name = Path.get_basename(dir);
			if (p.length == 2) name = p[0];
			else if (dir == home) name = "Home";
			it.text = name.make_valid();
			it.value = dir;
			it.id = "";
			it.run = files;
			it.tip = dir.make_valid();
			it.icon = dir == home ? "user-home" : "folder";
			this.view.add_item(it);
			n++;
		}
		string? settings = Environment.get_variable("NTRM_SETTINGS_CMD");
		var set = new Item();
		set.text = "Settings";
		set.id = "";
		set.icon = "preferences-system";
		if (settings != null) set.run = settings;
		else set.run = command({ Runtime.client_path(), "menu", "settings" });
		this.view.add_item(set);
		var term = new Item();
		term.text = "Terminal";
		term.id = "";
		term.icon = "utilities-terminal";
		term.run = command({ Runtime.client_path(), "term" });
		this.view.add_item(term);

		var menu = new GenericArray<string>();
		Item? lock_it = null;
		this.actions((name, cmd, icon, confirm) => {
			menu.add(name + "\t" + name + "\ticon=" + Lex.quote(icon) + (confirm ? " confirm=on danger=off" : "") +
				" run=" + Lex.quote(cmd));
			if (name == "Lock") {
				lock_it = new Item();
				lock_it.text = name;
				lock_it.id = "";
				lock_it.run = cmd;
				lock_it.icon = icon;
			}
		});
		this.view.screen.menus["ntrm.power"] = menu;
		if (lock_it == null && menu.length > 0) {
			lock_it = new Item();
			lock_it.text = "Power";
			lock_it.id = "";
			lock_it.icon = "system-shutdown";
		}
		if (lock_it != null) {
			lock_it.at = "footer";
			lock_it.menu = "ntrm.power";
			this.view.add_item(lock_it);
		}
	}

	// NTRM_BOOKMARKS_CMD (default `fmz --bookmarks') prints one folder a line,
	// or NAME, a tab and the folder; without it the file manager's GTK
	// bookmarks, and always the home folder first
	private static string[] bookmarks() {
		string[] r = { "Home\t" + Environment.get_home_dir() };
		string cmd = Environment.get_variable("NTRM_BOOKMARKS_CMD") ?? "fmz --bookmarks";
		string output = "";
		try {
			string[] argv;
			Shell.parse_argv(cmd, out argv);
			// a config file that hangs must not hang the menu
			string[] guarded = argv;
			if (Environment.find_program_in_path("timeout") != null) {
				guarded = { "timeout", "2" };
				foreach (var a in argv) guarded += a;
			}
			if (Environment.find_program_in_path(argv[0]) != null) {
				int status;
				Process.spawn_sync(null, guarded, null, SpawnFlags.SEARCH_PATH | SpawnFlags.STDERR_TO_DEV_NULL,
					null, out output, null, out status);
				if (status != 0) output = "";
			}
		} catch (Error e) {
			output = "";
		}
		// (both are null after a command or a file that failed)
		if (output != null) foreach (var line in output.split("\n")) if (line != "") r += line;
		if (r.length == 1) {
			string gtk = "";
			try {
				FileUtils.get_contents(Path.build_filename(Environment.get_user_config_dir(), "gtk-3.0", "bookmarks"), out gtk);
			} catch (FileError e) {}
			if (gtk != null) foreach (var line in gtk.split("\n")) {
				var p = line.split(" ", 2);
				string? dir = p.length > 0 && p[0].has_prefix("file://") ? File.new_for_uri(p[0]).get_path() : null;
				if (dir == null) continue;
				string entry = dir;
				if (p.length == 2) entry = p[1] + "\t" + dir;
				r += entry;
			}
		}
		foreach (var d in new UserDirectory[] { UserDirectory.DOCUMENTS, UserDirectory.DOWNLOAD, UserDirectory.PICTURES }) {
			unowned string? dir = Environment.get_user_special_dir(d);
			if (dir != null) r += dir;
		}
		return r;
	}

	private void read_more(string path) {
		if (!regular_file(path)) return;
		var f = FileStream.open(path, "r");
		if (f == null) return;
		f.seek(0, FileSeek.END);
		int64 size = f.tell();
		if (size < this.follow_pos) {
			this.follow_pos = 0;
			this.partial.truncate(0);
			this.view.clear();
		}
		// a large file: its last part
		if (size - this.follow_pos > 4 * 1024 * 1024) this.follow_pos = size - 4 * 1024 * 1024;
		if (size == this.follow_pos) return;
		f.seek((long) this.follow_pos, FileSeek.SET);
		uint8 buf[16384];
		size_t n;
		while ((n = f.read(buf)) > 0) {
			this.follow_pos += (int64) n;
			for (int i = 0; i < n; i++) {
				if (buf[i] == '\n') this.flush_partial(true);
				else if (buf[i] != 0 && this.partial.len < Limit.LINE) this.partial.append_c((char) buf[i]);
			}
		}
	}

	private void flush_partial(bool even_empty = false) {
		if (this.partial.len == 0 && !even_empty) return;
		this.view.add_text(this.partial.str.make_valid());
		this.partial.truncate(0);
	}
}

// the Wayland half of `:: source windows'
private bool wayland_windows(View view) {
#if WAYLAND
	int n = Wl.list();
	if (n < 0) return false;
	for (int i = 0; i < n; i++) {
		string title = Wl.title(i), app = Wl.app_id(i);
		if (title == "" && app == "") continue;
		var it = new Item();
		it.text = title != "" ? title : app;
		it.value = i.to_string();
		it.sub = app;
		it.icon = app != "" ? app + "," + app.down() + ",application-x-executable" : "application-x-executable";
		it.run = "";
		it.id = "window." + it.value;
		view.add_item(it);
	}
	view.screen.windows_listed = true;
	return true;
#else
	return false;
#endif
}
