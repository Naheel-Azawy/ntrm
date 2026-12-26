// One line of a view, and the file attributes shown for files.

public class Item : Object {
	public string  id      = "";
	public string  text    = "";
	public string? value   = null;   // default: the text
	public string  icon    = "";
	public string  sub     = "";
	public string  tip     = "";
	public string  run     = "";
	public string  confirm = "";
	public string  menu    = "";   // its own context menu
	public string  data    = "";   // `{data}' in the run lines of that menu
	public string  when    = "";   // "idle": only without a query, "search": only with one
	public int     section = 0;    // later sections stay below earlier ones
	public string  at      = "";
	public string  klass   = "";
	public string  fg      = "";
	public string  bg      = "";
	public bool    marked  = false;
	public bool    ellipsize = false; // bar: gives up room first
	public int     spacing = 0;       // bar: pixels between characters
	public bool    hover = true;      // bar: lights up under the pointer
	public string  show = "";         // accept puts that view in this one's place
	public string[]? fields = null;
	public int     score   = 0;
	public int     order   = 0;

	private bool info_tried = false;
	private FileInfo? finfo = null;

	// everything a line says about an item
	public string signature() {
		return string.joinv("\x1f", { this.text, this.id, this.value ?? "\x1e", this.icon, this.sub,
			this.tip, this.run, this.confirm, this.menu, this.data, this.when, this.section.to_string(),
			this.at, this.klass, this.fg, this.bg, this.ellipsize ? "e" : "", this.marked ? "m" : "", this.spacing.to_string(), this.hover ? "" : "s", this.show });
	}

	// was the file read, and has it changed since?
	public bool outdated(string path) {
		if (!this.info_tried) return false;
		var was = this.finfo;
		this.info_tried = false;
		this.finfo = null;
		unowned FileInfo? now = this.info(path);
		bool differs = (was == null) != (now == null);
		if (!differs && was != null) differs = was.get_size() != now.get_size() ||
			was.get_attribute_uint64("time::modified") != now.get_attribute_uint64("time::modified") ||
			was.get_attribute_uint32("unix::mode") != now.get_attribute_uint32("unix::mode") ||
			was.get_file_type() != now.get_file_type();
		return differs;
	}

	public string get_value(int field) {
		if (this.value != null) return this.value;
		if (this.fields != null && field >= 1) return field <= this.fields.length ? this.fields[field - 1] : "";
		return this.text;
	}

	public string shown(int field) {
		if (this.fields != null) return field >= 1 && field <= this.fields.length ? this.fields[field - 1] : "";
		return this.text;
	}

	public unowned FileInfo? info(string path) {
		if (!this.info_tried) {
			this.info_tried = true;
			try {
				this.finfo = File.new_for_path(path).query_info(
					"standard::size,standard::content-type,standard::type,time::modified,unix::mode",
					FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
			} catch (Error e) {
				this.finfo = null;
			}
		}
		return this.finfo;
	}

	public bool is_dir(string path) {
		var fi = this.info(path);
		if (fi == null) return false;
		if (fi.get_file_type() == FileType.DIRECTORY) return true;
		return fi.get_file_type() == FileType.SYMBOLIC_LINK && FileUtils.test(path, FileTest.IS_DIR);
	}

	// "@size", "@mtime", "@type", "@perm"
	public string attr(string path, string kind) {
		var fi = this.info(path);
		if (fi == null) return "";
		switch (kind) {
		case "@size":
			return this.is_dir(path) ? "" : format_size(fi.get_size());
		case "@mtime":
			var dt = fi.get_modification_date_time();
			return dt == null ? "" : dt.to_local().format("%Y-%m-%d %H:%M");
		case "@type":
			if (this.is_dir(path)) return "Folder";
			return ContentType.get_description(fi.get_content_type() ?? "");
		case "@perm":
			uint m = fi.get_attribute_uint32("unix::mode");
			var sb = new StringBuilder();
			for (int i = 0; i < 9; i++) sb.append_c((m & (1 << (8 - i))) != 0 ? "rwxrwxrwx"[i] : '-');
			return sb.str;
		default:
			return "";
		}
	}

	public double number(string path, string kind) {
		var fi = this.info(path);
		if (fi == null) return -1;
		if (kind == "@size") return this.is_dir(path) ? -1 : (double) fi.get_size();
		var dt = fi.get_modification_date_time();
		return dt == null ? -1 : (double) dt.to_unix();
	}

	public string file_tooltip(string path) {
		var sb = new StringBuilder(Path.get_basename(path));
		if (this.info(path) == null) return sb.str;
		sb.append("\n").append(this.attr(path, "@type"));
		if (!this.is_dir(path)) sb.append(" · ").append(this.attr(path, "@size"));
		sb.append("\nModified ").append(this.attr(path, "@mtime"));
		return sb.str;
	}
}

// Matching: fuzzy (a subsequence, better when the hits are together or start
// words), exact (a substring) or prefix. Case matters only if the query has
// a capital. Returns a score, or -1.
namespace Match {
	public int score(string text, string q, string mode, bool smart_case) {
		if (q == "") return 0;
		string t = smart_case ? text : text.down();
		if (mode == "exact") {
			int p = t.index_of(q);
			return p < 0 ? -1 : int.max(0, 10000 - p);
		}
		if (mode == "prefix") return t.has_prefix(q) ? int.max(0, 10000 - t.length) : -1;
		int total = 0;
		foreach (var part in q.split(" ")) {
			if (part == "") continue;
			int p = t.index_of(part);
			if (p >= 0) {
				total += 2000 - int.min(p, 500) + (p == 0 || !t[p - 1].isalnum() ? 500 : 0);
				continue;
			}
			int ti = 0, qi = 0, run = 0, s = 0;
			unichar qc, tc;
			if (!part.get_next_char(ref qi, out qc)) continue;
			while (t.get_next_char(ref ti, out tc)) {
				if (tc != qc) { run = 0; continue; }
				run++;
				s += 10 + run * 5;
				if (!part.get_next_char(ref qi, out qc)) { total += s; s = -1; break; }
			}
			if (s != -1) return -1;
		}
		return total + int.max(0, 200 - t.length);
	}
}
