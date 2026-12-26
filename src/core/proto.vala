// The line protocol: lexical rules, commands and data blocks.
// GLib only: used by both binaries and by the unit tests.

namespace Limit {
	public const int LINE     = 64 * 1024;
	public const int APC      = 16 * 1024 * 1024;
	public const int ITEMS    = 1000000;
	public const int VIEWS    = 64;
	public const int ELEMENTS = 64;
	public const int MARK     = 0xF8F0;    // starts a row mark of an element in tmux
	public const int RATE     = 20;        // new elements per second
	public const int DEPTH    = 4;         // nested terminals
	public const int BLOCK    = 8 * 1024 * 1024; // bytes of a menu/side/clip block
}

public class Cmd {
	public string                    name = "";
	public GenericArray<string>      args = new GenericArray<string>();
	public string                    sentinel = "";   // `<<SENT': a data block follows
	public HashTable<string, string> kv   = new HashTable<string, string>(str_hash, str_equal);

	public string arg(int i, string def = "") {
		return i < this.args.length ? this.args[i] : def;
	}
	public string get(string key, string def = "") {
		return this.kv.contains(key) ? this.kv[key] : def;
	}
	public bool has(string key) {
		return this.kv.contains(key);
	}
}

// One word of a command line: `text', `"te xt"', `key=text' or `key="te xt"'
public class Word {
	public string? key    = null;
	public string  val    = "";
	public bool    quoted = false;
}

namespace Lex {

	// string.replace() aborts on bytes that are not UTF-8; this does not
	public string sub(string s, string from, string to) {
		return s.contains(from) ? string.joinv(to, s.split(from)) : s;
	}

	public string one_line(string s) {
		if (s.index_of_char('\n') < 0 && s.index_of_char('\r') < 0) return s;
		return sub(sub(s, "\n", " "), "\r", " ");
	}

	public bool valid_id(string s) {
		if (s.length < 1 || s.length > 64) return false;
		for (int i = 0; i < s.length; i++) {
			char c = s[i];
			if (!(c.isalnum() || c == '_' || c == '.' || c == '-')) return false;
		}
		return true;
	}

	// a key is what may stand before `=' in a word
	private bool key_like(string s) {
		if (s.length == 0 || !s[0].isalpha()) return false;
		for (int i = 1; i < s.length; i++) {
			if (!(s[i].isalnum() || s[i] == '-' || s[i] == '_')) return false;
		}
		return true;
	}

	// Splits into words; null (and `err') if the quoting is wrong.
	public GenericArray<Word>? split(string s, out string err) {
		err = "";
		var words = new GenericArray<Word>();
		int i = 0, n = s.length;
		while (i < n) {
			if (s[i] == ' ' || s[i] == '\t') { i++; continue; }
			var w = new Word();
			int st = i;
			while (i < n && s[i] != ' ' && s[i] != '\t' && s[i] != '"' && s[i] != '=') i++;
			if (i < n && s[i] == '=' && key_like(s.substring(st, i - st))) {
				w.key = s.substring(st, i - st);
				i++;
				st = i;
			} else {
				i = st;
			}
			if (i < n && s[i] == '"') {
				var b = new StringBuilder();
				i++;
				bool closed = false;
				while (i < n) {
					char c = s[i];
					if (c == '\\' && i + 1 < n && (s[i + 1] == '"' || s[i + 1] == '\\')) {
						b.append_c(s[i + 1]);
						i += 2;
					} else if (c == '"') {
						closed = true;
						i++;
						break;
					} else {
						b.append_c(c);
						i++;
					}
				}
				if (!closed) { err = "unterminated quote"; return null; }
				if (i < n && s[i] != ' ' && s[i] != '\t') { err = "text after closing quote"; return null; }
				w.val = b.str;
				w.quoted = true;
			} else {
				while (i < n && s[i] != ' ' && s[i] != '\t') {
					if (s[i] == '"') { err = "quote inside a bare word"; return null; }
					i++;
				}
				w.val = s.substring(st, i - st);
			}
			words.add(w);
		}
		return words;
	}

	// A command word list as an argv (run=, preview=): `key=value' words
	// stay one word.
	public string[] argv(string s) {
		string err;
		var w = split(s, out err);
		string[] out_argv = {};
		if (w == null) return out_argv;
		for (int i = 0; i < w.length; i++) {
			out_argv += w[i].key != null ? w[i].key + "=" + w[i].val : w[i].val;
		}
		return out_argv;
	}

	// `{}' stands for the value; a word that is exactly `{}' stays one
	// argument whatever the value holds. No shell is involved.
	public string[] expand(string[] argv, string value) {
		string[] r = {};
		foreach (var a in argv) r += a == "{}" ? value : Lex.sub(a, "{}", value);
		return r;
	}

	public string strip_cr(string line) {
		return line.has_suffix("\r") ? line.substring(0, line.length - 1) : line;
	}

	public bool is_command(string line) {
		return line.has_prefix("::") && (line.length == 2 || line[2] == ' ' || line[2] == '\t');
	}

	// a line meant as an item, whatever it holds
	public string escape_item(string line) {
		return is_command(line) || line.has_prefix("\\") ? "\\" + line : line;
	}

	public string quote(string s) {
		return "\"" + sub(sub(s, "\\", "\\\\"), "\"", "\\\"") + "\"";
	}

	// bare if it can be, else quoted
	public string word(string s) {
		if (s == "") return "\"\"";
		for (int i = 0; i < s.length; i++) {
			if (s[i] == ' ' || s[i] == '\t' || s[i] == '"' || s[i] == '=' || s[i] == '\\') return quote(s);
		}
		return s;
	}

	public Cmd? command(string line, out string err) {
		err = "";
		var words = split(line.substring(2), out err);
		if (words == null) return null;
		if (words.length == 0 || words[0].key != null || words[0].quoted) {
			err = "missing command name";
			return null;
		}
		var c = new Cmd();
		c.name = words[0].val;
		bool bare = false;   // the last positional word
		for (int i = 1; i < words.length; i++) {
			var w = words[i];
			if (w.key != null) c.kv[w.key] = w.val;
			// settings: a bare word is that key switched on
			else if (!w.quoted && (c.name == "set" || c.name == "window" || c.name == "term")) c.kv[w.val] = "on";
			else {
				c.args.add(w.val);
				bare = !w.quoted;
			}
		}
		// quoted, it is text that happens to begin with `<<'
		int last = c.args.length - 1;
		if (bare && c.args[last].has_prefix("<<") && c.args[last].length > 2) {
			c.sentinel = c.args[last].substring(2);
			c.args.remove_index(last);
		}
		return c;
	}
}

// Where parsed lines go
public abstract class Sink {
	public abstract void item(string text);
	public abstract void command(Cmd cmd, GenericArray<string>? block);
	public abstract void error(string message, int line);
}

// Feeds lines to a sink; keeps an open data block between calls.
public class Parser {
	private unowned Sink sink;
	private Cmd? block_cmd = null;
	private string sentinel = "";
	private GenericArray<string>? block = null;
	private size_t block_bytes = 0;
	public int lineno = 0;

	public Parser(Sink sink) {
		this.sink = sink;
	}

	public void feed(string raw) {
		this.lineno++;
		string line = Lex.strip_cr(raw);
		if (line.length > Limit.LINE) {
			this.sink.error("line too long", this.lineno);
			return;
		}
		if (!line.validate()) line = line.make_valid();

		if (this.block_cmd != null) {
			if (line == this.sentinel) {
				var c = this.block_cmd;
				var b = this.block;
				this.block_cmd = null;
				this.block = null;
				// for `items' the second call ends a `list=' block
				if (c.name != "items") this.sink.command(c, b);
				else if (c.has("list")) this.sink.command(c, b);
			} else if (this.block_cmd.name == "items") {
				this.sink.item(line);
			} else {
				this.block_bytes += line.length + 1;
				if (this.block_bytes <= Limit.BLOCK) this.block.add(line);
			}
			return;
		}
		if (Lex.is_command(line)) {
			string err;
			var c = Lex.command(line, out err);
			if (c == null) {
				this.sink.error(err, this.lineno);
				return;
			}
			if (c.sentinel != "") {
				this.sentinel    = c.sentinel;
				this.block_cmd   = c;
				this.block       = new GenericArray<string>();
				this.block_bytes = 0;
				// its lines are items, not a block to keep: say where it starts
				if (c.name == "items" && c.has("list")) this.sink.command(c, null);
				return;
			}
			this.sink.command(c, null);
			return;
		}
		this.sink.item(line.has_prefix("\\") ? line.substring(1) : line);
	}
}

// What is sent back: `NAME N key=value...' and N value lines
public class Event {
	public string name;
	public GenericArray<string> values = new GenericArray<string>();
	private GenericArray<string> keys  = new GenericArray<string>();

	public Event(string name) {
		this.name = name;
	}

	public Event key(string k, string v) {
		this.keys.add(k + "=" + Lex.word(Lex.sub(v, "\n", " ")));
		return this;
	}

	public Event value(string v) {
		this.values.add(Lex.sub(Lex.sub(v, "\n", "\\n"), "\r", "\\r"));
		return this;
	}

	public string to_string() {
		var b = new StringBuilder();
		b.append_printf("%s %d", this.name, this.values.length);
		for (int i = 0; i < this.keys.length; i++) b.append_c(' ').append(this.keys[i]);
		b.append_c('\n');
		for (int i = 0; i < this.values.length; i++) b.append(this.values[i]).append_c('\n');
		return b.str;
	}
}

// Reassembles events from a line stream
public class EventReader {
	private Event? cur = null;
	private int    left = 0;

	// the event, once its last line is in
	public Event? feed(string line) {
		if (this.cur == null) {
			string err;
			var w = Lex.split(line, out err);
			if (w == null || w.length < 2) return null;
			this.cur  = new Event(w[0].val);
			this.left = int.parse(w[1].val);
			for (int i = 2; i < w.length; i++) {
				if (w[i].key != null) this.cur.key(w[i].key, w[i].val);
			}
		} else {
			this.cur.values.add(line);
			this.left--;
		}
		if (this.left > 0) return null;
		var e = this.cur;
		this.cur = null;
		return e;
	}
}
