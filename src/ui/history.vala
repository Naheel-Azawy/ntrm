// What was started from views with `history=NAME', for `:: source' to put the
// often and lately used first. A line is COUNT, TIME and KEY, tab separated,
// in $XDG_CACHE_HOME/ntrm/history-NAME.

namespace History {

	const int KEEP = 200;

	string path(string name) {
		return Path.build_filename(Environment.get_user_cache_dir(), "ntrm", "history-" + name);
	}

	private class Entry {
		public int count;
		public int64 time;
		public string key;
		// a use counts half as much after two weeks
		public double score(int64 now) {
			return this.count * Math.pow(0.5, double.max(0, now - this.time) / (14 * 86400.0));
		}
	}

	private GenericArray<Entry> load(string name) {
		var r = new GenericArray<Entry>();
		if (!Lex.valid_id(name)) return r;
		string text;
		try {
			FileUtils.get_contents(path(name), out text);
		} catch (FileError e) {
			return r;
		}
		foreach (var line in text.split("\n")) {
			var p = line.split("\t", 3);
			if (p.length != 3 || p[2] == "" || r.length >= KEEP) continue;
			var e = new Entry();
			e.count = int.parse(p[0]).clamp(1, 1000000);
			e.time = int64.parse(p[1]);
			e.key = p[2];
			r.add(e);
		}
		return r;
	}

	// the keys, best first
	public string[] top(string name) {
		var list = load(name);
		int64 now = get_real_time() / 1000000;
		list.sort_with_data((a, b) => {
			double x = a.score(now), y = b.score(now);
			return x > y ? -1 : x < y ? 1 : strcmp(a.key, b.key);
		});
		string[] r = {};
		foreach (unowned Entry e in list.data) r += e.key;
		return r;
	}

	public void add(string name, string key) {
		if (!Lex.valid_id(name) || key == "" || key.index_of_char('\n') >= 0) return;
		var list = load(name);
		int64 now = get_real_time() / 1000000;
		var text = new StringBuilder();
		int count = 1;
		foreach (unowned Entry e in list.data) if (e.key == key) count = e.count + 1;
		text.append("%d\t%s\t%s\n".printf(count, now.to_string(), key));
		int n = 1;
		foreach (unowned Entry e in list.data) {
			if (e.key == key || n++ >= KEEP) continue;
			text.append("%d\t%s\t%s\n".printf(e.count, e.time.to_string(), e.key));
		}
		DirUtils.create_with_parents(Path.get_dirname(path(name)), 0700);
		try {
			// written whole and renamed, readable by the user only
			FileUtils.set_contents_full(path(name), text.str, -1, FileSetContentsFlags.CONSISTENT, 0600);
		} catch (FileError e) {}
	}
}
