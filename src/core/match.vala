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

	// What of `text' made it match: pairs of byte offsets, start and end. Letters
	// apart from each other are taken where they are closest together
	public int[] spans(string text, string q, string mode, bool smart_case) {
		var found = new Spans();
		if (q == "" || mode == "off" || !text.validate()) return found.list;
		// lower case may take more or fewer bytes: `at' leads back to the text
		var low = new StringBuilder();
		int[] at = {};
		int i = 0, from = 0;
		unichar c;
		while (text.get_next_char(ref i, out c)) {
			string l = smart_case ? c.to_string() : c.to_string().down();
			for (int k = 0; k < l.length; k++) at += from;
			low.append(l);
			from = i;
		}
		at += text.length;
		unowned string t = low.str;
		if (mode == "exact" || mode == "prefix") {
			int p = mode == "exact" ? t.index_of(q) : t.has_prefix(q) ? 0 : -1;
			if (p >= 0) found.add(at, p, p + q.length);
			return found.list;
		}
		foreach (var part in q.split(" ")) {
			if (part == "") continue;
			int p = t.index_of(part);
			if (p >= 0) found.add(at, p, p + part.length);
			else scattered(found, at, t, part);
		}
		return found.list;
	}

	private void scattered(Spans found, int[] at, string t, string part) {
		// forward to where the last letter is first reached, then back from there
		int ti = 0, qi = 0;
		unichar tc = 0, qc = 0;
		if (!part.get_next_char(ref qi, out qc)) return;
		bool all = false;
		while (!all && t.get_next_char(ref ti, out tc)) if (tc == qc) all = !part.get_next_char(ref qi, out qc);
		if (!all) return;
		int[] hits = {};
		qi = part.length;
		part.get_prev_char(ref qi, out qc);
		while (true) {
			int end = ti;
			if (!t.get_prev_char(ref ti, out tc)) return;
			if (tc != qc) continue;
			hits += ti;
			hits += end;
			if (!part.get_prev_char(ref qi, out qc)) break;
		}
		for (int k = hits.length - 2; k >= 0; k -= 2) found.add(at, hits[k], hits[k + 1]);
	}
}

class Spans {
	public int[] list = {};

	public void add(int[] at, int a, int b) {
		int x = at[a], y = at[b];
		// part of what one letter became in lower case: the whole letter
		for (int k = b; y <= x && k < at.length; k++) y = at[k];
		int n = this.list.length;
		if (n > 0 && this.list[n - 1] == x) this.list[n - 1] = y;
		else {
			this.list += x;
			this.list += y;
		}
	}
}
