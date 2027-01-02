// The command line, shared by both binaries. Every `--key=value' is the same
// key of `:: set', `:: window' or `:: term'.

public const string VERSION = "0.1";

public const string[] SET_KEYS = {
	"layout", "prompt", "header", "placeholder", "query", "search", "highlight", "multi", "cursor", "sort",
	"fields", "label", "value", "columns", "files", "base", "thumbs", "preview", "preview-at",
	"preview-size", "preview-as", "path", "status", "empty", "ansi", "run", "stay", "report",
	"icon-size", "group", "path-home", "empty-icon", "empty-filtered", "status-right", "remember",
	"side", "side-active", "menu", "menu-empty", "label-at", "grid-columns", "max-columns",
	"side-below", "preview-below", "search-at", "search-command", "search-delay", "search-run", "shell",
	"closes", "back", "type-to", "history", "label-width",
	"gap", "symbol-font", "symbol-pad"
};
public const string[] WINDOW_KEYS = {
	"css", "nb", "nf", "sb", "sf", "clip",
	"title", "class", "size", "pos", "float", "dock", "monitor", "margin", "unfocus",
	"opacity", "solid", "mode", "modal", "keep", "place", "fullscreen",
	"fg", "bg", "on-eof", "popup", "lazy", "radius", "picture",
	"anchor"   // added by the client for an inline element in tmux
};
public const string[] TERM_KEYS = {
	"font", "palette", "background", "foreground", "cursor-shape", "scrollback", "trust", "bidi"
};

public enum Kind { TERM, MENU, SCRIPT, EXEC, SHOW, ASK }

public class Invocation {
	public Kind kind = Kind.TERM;
	public GenericArray<string> preamble = new GenericArray<string>(); // protocol lines
	public string[] cmd = {};        // exec and term: the command
	public string[] files = {};      // show
	public bool window = false;
	public bool in_line = false;
	public bool modal  = false;
	public bool hold = false;     // show: stays until the program is ended
	public string tty = "";       // the terminal to draw in, not the controlling one
	public string id   = "";
	public bool input  = false;      // ask --input
	public string builtin = "";      // menu apps, power, settings, start
	private string[] options = {};
	private string[] late = {};      // lines of a built-in menu after the options
	public string aux = "";          // script: a second input (a FIFO)
	public string? error = null;

	public string setting(string key, string def = "") {
		// the last `key=' wins
		for (int i = preamble.length - 1; i >= 0; i--) {
			string err;
			var c = Lex.command(preamble[i], out err);
			if (c != null && c.has(key)) return c.get(key);
		}
		return def;
	}

	private void set_key(string k, string v) {
		string? t = k in SET_KEYS ? "set" : k in WINDOW_KEYS ? "window" : k in TERM_KEYS ? "term" : null;
		if (t == null) {
			this.error = "unknown option --" + k;
			return;
		}
		this.preamble.add(":: %s %s=%s".printf(t, k, Lex.quote(Lex.sub(v, "\n", " "))));
	}

	public static bool stdin_is_input() {
		Posix.Stat st;
		if (Posix.fstat(0, out st) != 0) return false;
		return Posix.S_ISFIFO(st.st_mode) || Posix.S_ISSOCK(st.st_mode) || Posix.S_ISREG(st.st_mode);
	}

	public static Invocation parse(string[] argv) {
		var inv = new Invocation();
		string[] a = argv[1:argv.length];
		// `#!/usr/bin/ntrm exec sh' arrives as one argument
		if (a.length > 0 && a[0].has_prefix("exec ")) {
			string[] split = {};
			foreach (var w in a[0].split(" ")) if (w != "") split += w;
			for (int k = 1; k < a.length; k++) split += a[k];
			a = split;
		}
		string sub = "";
		if (a.length > 0 && a[0] in new string[] { "term", "menu", "script", "exec", "show", "ask" }) {
			sub = a[0];
			a = a[1:a.length];
		}
		string[] rest = {};
		string[] opts = {};
		string ask_ok = "", ask_cancel = "", ask_value = "";
		int i = 0;
		for (; i < a.length; i++) {
			string w = a[i];
			if (w == "-e" && (sub == "" || sub == "term")) {
				inv.cmd = a[i + 1:a.length];
				if (inv.cmd.length == 0) inv.error = "-e needs a command";
				sub = "term";
				break;
			}
			if (w == "--") {
				if (sub == "exec") {
					inv.cmd = a[i + 1:a.length];
					break;
				}
				for (i++; i < a.length; i++) rest += a[i];
				break;
			}
			// as dmenu and gmenu have them: the value may be the next word
			if (w in new string[] { "-nb", "-nf", "-sb", "-sf", "--nb", "--nf", "--sb", "--sf", "--css" }) {
				if (i + 1 >= a.length) {
					inv.error = "%s needs a value".printf(w);
					break;
				}
				opts += w.substring(w.has_prefix("--") ? 2 : 1) + "=" + a[++i];
				continue;
			}
			if (w.has_prefix("--")) {
				opts += w.substring(2);
				continue;
			}
			if (sub == "exec") {
				inv.cmd = a[i:a.length];
				break;
			}
			rest += w;
		}

		switch (sub) {
		case "term":   inv.kind = Kind.TERM;   break;
		case "menu":   inv.kind = Kind.MENU;   break;
		case "script": inv.kind = Kind.SCRIPT; break;
		case "exec":   inv.kind = Kind.EXEC;   break;
		case "show":   inv.kind = Kind.SHOW;   break;
		case "ask":    inv.kind = Kind.ASK;    break;
		default:       inv.kind = stdin_is_input() ? Kind.SCRIPT : Kind.TERM; break;
		}

		if (inv.kind == Kind.MENU) inv.preamble.add(":: set ansi=off");

		// the built-in menus. Their settings come first: options override them
		if (inv.kind == Kind.MENU && rest.length == 1 && rest[0] == "start") {
			inv.builtin = rest[0];
			rest = {};
			inv.options = opts;
			start_menu(inv);
		} else if (inv.kind == Kind.MENU && rest.length == 1 && (rest[0] == "apps" || rest[0] == "power" || rest[0] == "settings")) {
			inv.builtin = rest[0];
			rest = {};
			bool apps = inv.builtin == "apps";
			// power as gmenu has it: a search box, then three columns of
			// icons with their names beside them
			inv.preamble.add(apps ? ":: set layout=grid icon-size=64 prompt=Apps history=apps" :
				inv.builtin == "settings" ? ":: set layout=grid icon-size=48 max-columns=4 prompt=Settings" :
				":: set layout=grid icon-size=48 label-at=right max-columns=3");
			// in the terminal the size is in cells: leave it to the host there
			if (!("inline" in opts)) inv.preamble.add(":: window size=" + (apps ? "45%x80%" : "fitxfit"));
		}

		string place = "";
		foreach (var o in opts) {
			// --south --east is --place=south,east
			if (o in new string[] { "center", "north", "south", "east", "west" }) {
				place += (place == "" ? "" : ",") + o;
				continue;
			}
			int eq = o.index_of_char('=');
			string k = eq < 0 ? o : o.substring(0, eq);
			string v = eq < 0 ? "on" : o.substring(eq + 1);
			if (k == "window") inv.window = true;
			else if (k == "inline") inv.in_line = true;
			else if (k == "modal" && inv.kind == Kind.SHOW) inv.modal = true;
			else if (k == "hold" && inv.kind == Kind.SHOW) inv.hold = v == "on";
			else if (k == "tty" && inv.kind != Kind.TERM) { inv.tty = v; inv.in_line = true; }
			else if (k == "id") inv.id = v;
			else if (k == "aux" && inv.kind == Kind.SCRIPT) inv.aux = v;
			else if (k == "ok" && inv.kind == Kind.ASK) ask_ok = v;
			else if (k == "cancel" && inv.kind == Kind.ASK) ask_cancel = v;
			else if (k == "input" && inv.kind == Kind.ASK) { inv.input = true; ask_value = eq < 0 ? "" : v; }
			// --transparent is the other way to say solid=off
			else if (k == "transparent") inv.set_key("solid", v == "on" ? "off" : "on");
			else inv.set_key(k, v);
		}
		if (place != "") inv.set_key("place", place);
		if (inv.id != "" && !Lex.valid_id(inv.id)) inv.error = "bad --id";

		if (inv.kind == Kind.SHOW) {
			inv.files = rest;
		} else if (inv.kind == Kind.ASK) {
			if (rest.length != 1) inv.error = "ask needs one text";
			else {
				var l = new StringBuilder(":: ask q kind=");
				l.append(inv.input ? "input" : "confirm");
				l.append(" text=").append(Lex.quote(Lex.sub(rest[0], "\n", " ")));
				if (ask_ok != "") l.append(" ok=").append(Lex.quote(ask_ok));
				if (ask_cancel != "") l.append(" cancel=").append(Lex.quote(ask_cancel));
				if (ask_value != "") l.append(" value=").append(Lex.quote(ask_value));
				inv.preamble.add(l.str);
			}
		} else if (inv.kind == Kind.EXEC) {
			if (inv.cmd.length == 0) inv.error = "exec needs a command";
		} else if (rest.length > 0) {
			inv.error = "unexpected argument '%s'".printf(rest[0]);
		}
		if (inv.builtin != "") {
			if (inv.builtin != "start") inv.preamble.add(":: source " + inv.builtin);
			foreach (unowned string l in inv.late) inv.preamble.add(l);
			if (!inv.in_line) inv.window = true;
		}
		if (inv.setting("dock") != "") inv.window = true;
		return inv;
	}

	// Two views side by side, made of nothing a script could not send itself
	private static void start_menu(Invocation inv) {
		string find = Environment.get_variable("NTRM_SEARCH_CMD") ?? "locate -i -b -l 40 -- {}";
		string self = Runtime.client_path();
		// a found file is shown where it is, in fmz; without fmz it is opened
		string? fmz = Environment.find_program_in_path("fmz");
		// not `??' over a ternary: valac frees the joined string before copying it
		string open = "xdg-open {}";
		if (fmz != null)
			open = "env " + Lex.quote("FMZ_NTRM=" + self) + " " + Lex.quote(fmz) + " --menu ntrm --select {}";
		string? given = Environment.get_variable("NTRM_OPEN_CMD");
		if (given != null) open = given;
		if (!("inline" in inv.options)) inv.preamble.add(":: window size=680x560");
		inv.preamble.add(":: view apps layout=list icon-size=32 placeholder=\"Search programs and files\" " +
			"search-at=bottom history=apps closes=window shell=\"$\" search-run=" + Lex.quote(open) +
			" search-command=" + Lex.quote(find));
		inv.late = {
			":: tool tool.sidebar icon=sidebar-show-right-symbolic side=end do=toggle-side when=narrow tip=\"Places and power (F9)\"",
			":: bind f9 toggle-side",
			":: item \"All apps\" at=footer icon=applications-other,applications-all,application-x-executable show=all",
			":: source apps recent=8",
			// the whole list as a grid, in the left pane's place when asked for
			":: view all layout=grid icon-size=48 placeholder=\"Search programs\" search-at=bottom " +
			"history=apps closes=window back=apps shell=\"$\"",
			":: tool tool.sidebar icon=sidebar-show-right-symbolic side=end do=toggle-side when=narrow tip=\"Places and power (F9)\"",
			":: bind f9 toggle-side",
			":: item \"Back\" at=footer icon=go-previous show=apps",
			":: source apps power=search",
			":: view places layout=list icon-size=24 search=off closes=window type-to=apps",
			":: source places",
			":: show apps",
			":: show places at=right size=30 narrow-below=520 narrow=drawer"
		};
	}

	public const string HELP = """ntrm - terminal, menus and small interfaces from one protocol

Usage:
  ntrm [--key=value...] [-e CMD...]   terminal (script mode if stdin is piped)
  ntrm term [--key=value...] [-e CMD...]
  ntrm menu [--key=value...]          pick lines of stdin, print the choice
  ntrm menu apps|power|settings       application launcher, power, settings
  ntrm menu start                     start menu: programs, files, places, power
  ntrm script [--aux=FIFO] [--key=value...]   protocol on stdin, events on stdout
  ntrm --inside                       status 0 inside an ntrm terminal
  ntrm key [--pid=PID|--tty=PATH] KEY...
                  presses the first KEY that the menu or script shown in
                  that terminal has a use for; status 1 if there is none
  ntrm exec [--window|--inline] CMD...   run CMD, speaking the protocol
  ntrm show [--modal] [--hold] [--id=ID] [FILE...]   images or text
                  --hold: stays until the command is ended
                  --tty=PATH: in the ntrm terminal on PATH, for a
                  program that has no controlling terminal
  ntrm ask TEXT [--ok=L] [--cancel=L] [--input[=DEFAULT]]
  ntrm shell-lib                      print the POSIX shell library
  ntrm --help | --version

Without a subcommand: a FIFO, socket or regular file on stdin means script
mode; a terminal, /dev/null or a closed stdin means terminal.

Inside an ntrm terminal (and tmux in it) menus appear inline; elsewhere, or
with --window, in a window. Colors are those of the GTK 4 theme.
--transparent lets what is behind a window through, --solid does not.
Floating windows open centred; --north --south --east --west, or
--place=north,east, move them.

Looks of a window (an inline menu that is given one opens a window):
  --css=STR             CSS file or string
  --nb=STR, -nb STR     normal background color
  --nf=STR, -nf STR     normal foreground color
  --sb=STR, -sb STR     selected item background color
  --sf=STR, -sf STR     selected item foreground color

Every --key=value is that key of `:: set',
`:: window' or `:: term' (see PROTOCOL.md).
""";
}
