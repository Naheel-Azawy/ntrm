// Core tests: no display needed.
int fails = 0;
void check(bool ok, string what) {
	if (!ok) { fails++; stderr.printf("FAIL %s\n", what); }
}

class Rec : Sink {
	public StringBuilder log = new StringBuilder();
	public override void item(string t) { log.append("i[" + t + "]"); }
	public override void command(Cmd c, GenericArray<string>? b) {
		log.append("c[" + c.name);
		foreach (unowned string a in c.args.data) log.append(" " + a);
		if (c.has("text")) log.append(" text=" + c.get("text"));
		if (b != null) log.append(" block=%d".printf(b.length));
		log.append("]");
	}
	public override void error(string m, int l) { log.append("e"); }
}

string run(string[] lines) {
	var r = new Rec();
	var p = new Parser(r);
	foreach (var l in lines) p.feed(l);
	return r.log.str;
}

string filt(Filter f, string s, int step = 0) {
	var o = new ByteArray();
	unowned uint8[] d = s.data;
	int n = s.length;
	if (step <= 0) step = n;
	for (int i = 0; i < n; i += step) f.filter((uint8*) d + i, int.min(step, n - i), o);
	uint8[] z = { 0 };
	o.append(z);
	return (string) o.data;
}

string spans(string t, string q, string mode = "fuzzy") {
	var b = new StringBuilder();
	var s = Match.spans(t, q, mode, q.down() != q);
	for (int i = 0; i < s.length; i += 2) b.append("[" + t.substring(s[i], s[i + 1] - s[i]) + "]");
	return b.str;
}

void test_spans() {
	check(spans("README.md", "read") == "[READ]", "spans: word");
	check(spans("readme README", "READ") == "[READ]", "spans: capital: " + spans("readme README", "READ"));
	check(spans("one two three", "two thr") == "[two][thr]", "spans: words");
	check(spans("a_b_config_abc.c", "abc.") == "[abc.]", "spans: together");
	check(spans("axxb a-b", "a-") == "[a-]", "spans: first together");
	check(spans("abcXdYef", "bdf") == "[b][d][f]", "spans: apart: " + spans("abcXdYef", "bdf"));
	check(spans("a...ab.c", "abc") == "[ab][c]", "spans: closest: " + spans("a...ab.c", "abc"));
	check(spans("İstanbul ÉTÉ", "été") == "[ÉTÉ]", "spans: bytes of lower case");
	check(spans("İstanbul", "ist") != "", "spans: longer in lower case");
	check(spans("السلام عليكم", "عليكم") == "[عليكم]", "spans: arabic");
	check(spans("abcabc", "bc", "exact") == "[bc]" && spans("abcabc", "bc", "prefix") == "", "spans: modes");
	check(spans("abc", "xyz") == "" && spans("abc", "") == "" && spans("abc", "a", "off") == "", "spans: none");
	var pick = new Rand.with_seed(7);
	for (int n = 0; n < 20000; n++) {
		string[] al = { "a", "B", "b", "İ", "ß", "É", "é", " ", "-", "ع", "Σ", "漢", "ẞ" };
		string t = "", q = "";
		for (int k = pick.int_range(0, 9); k > 0; k--) t += al[pick.int_range(0, al.length)];
		for (int k = pick.int_range(0, 5); k > 0; k--) q += al[pick.int_range(0, al.length)];
		var s = Match.spans(t, q, "fuzzy", q.down() != q);
		for (int i = 0; i < s.length; i += 2)
			if (s[i] < 0 || s[i] >= s[i + 1] || s[i + 1] > t.length || !t.substring(s[i], s[i + 1] - s[i]).validate()) {
				check(false, "spans: bounds: " + t + " / " + q);
				n = 20000;
			}
	}
}

bool better(string a, string b, string q) {
	bool smart = q.down() != q;
	return Match.score(a, q, "fuzzy", smart) > Match.score(b, q, "fuzzy", smart);
}

void test_scores() {
	check(better("MNT  /dev/sdc1  (14.6G)", "/home/x/2021_Work_QU_smartgrid_security", "sdc"), "score: whole before scattered");
	check(better("a/b/c/d/e/f/g/h/i/j/abcdefghijklmnopqrstuvwxyz0123456789", "abcdefghijklmnopqrstuvwxyz012345678_9", "abcdefghijklmnopqrstuvwxyz0123456789"), "score: also when long");
	check(better("my read", "readme", "read"), "score: a word before the start of one");
	check(better("readme", "bread", "read"), "score: a start before the middle");
	check(better("bread x/read", "bread x/dread", "read"), "score: best place, not the first");
	check(better("read", "read x", "read"), "score: shorter first");
	check(better("one two", "two o_n_e", "one two"), "score: all words whole");
	check(better("b سلام", "bسلام", "سلام"), "score: words that are not ASCII");
	check(spans("bread read", "read") == "[read]" && Match.spans("bread read", "read", "fuzzy", false)[0] == 6, "score: tinted where it counts");
	check(Match.score("abc", "abd", "fuzzy", false) == -1, "score: none");
}

Mosaic tiles_of(double[] ratios) {
	var list = new GenericArray<Tile>();
	foreach (double r in ratios) {
		var t = new Tile();
		t.at = list.length;
		t.ratio = r;
		list.add(t);
	}
	return new Mosaic(list);
}

string seen_in(Mosaic m) {
	var b = new StringBuilder();
	for (int i = 0; i < m.tiles.length; i++)
		b.append((i == 0 ? "" : m.tiles[i].row == m.tiles[i - 1].row ? " " : "/") + m.tiles[i].at.to_string());
	return b.str;
}

// inside the room, and none over another
bool sound(Mosaic m, int width, int height) {
	for (int i = 0; i < m.tiles.length; i++) {
		unowned Tile a = m.tiles[i];
		if (a.x < 0 || a.y < 0 || a.cw < 1 || a.ch < 1 || a.x + a.cw > width || a.y + a.ch > height) return false;
		for (int k = 0; k < i; k++) {
			unowned Tile b = m.tiles[k];
			if (a.x < b.x + b.cw && b.x < a.x + a.cw && a.y < b.y + b.ch && b.y < a.y + a.ch) return false;
		}
	}
	return true;
}

void test_mosaic() {
	int a, b;
	check(Mosaic.pair("1280x720", "x", 1, out a, out b) && a == 1280 && b == 720, "a size");
	check(Mosaic.pair("-1920,0", ",", -Mosaic.MOST, out a, out b) && a == -1920 && b == 0, "a position");
	foreach (var bad in new string[] { "", "x", "0x5", "5x-1", "5", "5x5x5", "5x5k", "99999999999x5", "200000x5" })
		check(!Mosaic.pair(bad, "x", 1, out a, out b) && a == 0 && b == 0, "no size: " + bad);

	var m = tiles_of({ 1.6, 1.6, 1.6, 1.6 });
	m.pack(1600, 1000, 10, 30, 10, 100);
	check(seen_in(m) == "0 1/2 3", "four alike are two by two");
	check(m.go("down", 1, 0) == 3 && m.go("up", 1, 0) == -1 && m.go("left", 0, 0) == 3 && m.go("last", 0, 0) == 3, "ways from an item");
	m.pack(3000, 400, 10, 30, 10, 100);
	check(seen_in(m) == "0 1 2 3", "a wide room has one row");
	check(tiles_of({}).pack(100, 100, 10, 30, 10, 100) == 0, "nothing");

	// what is too much for the room goes on below it
	double[] many = {};
	for (int i = 0; i < 200; i++) many += 0.5 + i % 5;
	m = tiles_of(many);
	int high = m.pack(800, 600, 10, 30, 10, 100);
	check(high > 600 && sound(m, 800, high) && high == m.pack(800, 0, 10, 30, 10, 100), "scrolled");
	int page = m.go("page-down", 0, 600);
	check(page > 0 && m.go("page-up", page, 600) >= 0, "a page");

	// where windows are is where their pictures are
	int[,] at = { { 960, 0, 960, 540 }, { 0, 0, 960, 540 }, { 960, 540, 960, 540 }, { 0, 540, 960, 540 } };
	var list = new GenericArray<Tile>();
	for (int i = 0; i < 4; i++) {
		var t = new Tile();
		t.at = i;
		t.w = at[i, 2];
		t.h = at[i, 3];
		t.placed = true;
		t.cx = at[i, 0] + t.w / 2;
		t.cy = at[i, 1] + t.h / 2;
		list.add(t);
	}
	m = new Mosaic(list);
	m.pack(1920, 1080, 10, 30, 10, 100);
	check(seen_in(m) == "1 0/3 2", "placed as they are");

	m = tiles_of({ 1.6, 1.6, 1.6 });
	m.pack(1600, 1000, 10, 30, 10, 100);
	check(seen_in(m) == "0 1/2", "what does not fill a row is last");

	// two desktops: one with halves and something over them, one with two alike
	var groups = new GenericArray<GroupTile>();
	for (int i = 0; i < 2; i++) groups.add(new GroupTile(1000, 500));
	int[,] inside = { { 0, 0, 0, 500, 500 }, { 0, 500, 0, 500, 500 }, { 0, 300, 101, 400, 300 }, { 1, 0, 0, 1000, 500 }, { 1, 0, 0, 1000, 500 } };
	list = new GenericArray<Tile>();
	for (int i = 0; i < 5; i++) {
		var t = new Tile();
		t.at = i;
		t.row = inside[i, 0];
		t.w = inside[i, 3];
		t.h = inside[i, 4];
		t.cx = inside[i, 1] + t.w / 2;
		t.cy = inside[i, 2] + t.h / 2;
		list.add(t);
	}
	var packed = new GenericArray<Tile>();
	foreach (var g in groups.data) packed.add(g);
	m = new Mosaic(packed);
	m.pack(1000, 1100, 0, 20, 10, 100);
	foreach (var g in groups.data) g.frame(20);
	foreach (var t in list.data) groups[t.row].put(t);
	check(list[0].x + list[0].cw == list[1].x && list[0].ch == groups[0].fh && list[3].cw == groups[1].fw, "what touches still does");
	check(groups[0].fw == 2 * groups[0].fh && groups[0].fy + groups[0].fh + 20 <= groups[1].fy, "groups keep their shape");
	var inner = new Groups(groups, list, { 2, -1 });
	check(inner.go("left", 2, 0) == 0 && inner.go("right", 2, 0) == 1 && inner.go("right", 0, 0) == 2, "sides in a group");
	check(inner.go("down", 2, 0) == 3 || inner.go("down", 2, 0) == 4, "below is the next group");
	check((inner.go("up", 3, 0) == 0 || inner.go("up", 3, 0) == 1) && inner.go("up", 2, 0) == -1, "a group is entered at what is nearest");
	check(inner.go("right", 3, 0) == 4 && inner.go("left", 4, 0) == 3, "one over another");
	check(inner.go("left", 3, 0) == 1 && inner.go("first", 4, 0) == 2, "around the groups");

	// desktops as they are: all of it can be reached, and up and down stay in line
	var around = new Rand.with_seed(5);
	bool all = true, straight = true;
	for (int round = 0; round < 500; round++) {
		groups = new GenericArray<GroupTile>();
		list = new GenericArray<Tile>();
		packed = new GenericArray<Tile>();
		int[] entry = {};
		for (int g = around.int_range(1, 8); g > 0; g--) {
			groups.add(new GroupTile(1920, 1047));
			packed.add(groups[groups.length - 1]);
			// split in two as bspwm does, with something over it at times
			int[] x = { 0 }, y = { 0 }, w = { 1920 }, h = { 1047 };
			for (int k = around.int_range(0, 4); k > 0; k--) {
				int cut = around.int_range(0, x.length);
				if (w[cut] >= h[cut]) { w[cut] /= 2; x += x[cut] + w[cut]; y += y[cut]; w += w[cut]; h += h[cut]; }
				else { h[cut] /= 2; x += x[cut]; y += y[cut] + h[cut]; w += w[cut]; h += h[cut]; }
			}
			if (around.boolean()) { x += around.int_range(0, 1200); y += around.int_range(0, 600); w += 600; h += 400; }
			entry += list.length + around.int_range(0, x.length);
			for (int k = 0; k < x.length; k++) {
				var t = new Tile();
				t.at = list.length;
				t.row = groups.length - 1;
				t.w = w[k];
				t.h = h[k];
				t.cx = x[k] + t.w / 2;
				t.cy = y[k] + t.h / 2;
				list.add(t);
			}
		}
		m = new Mosaic(packed);
		m.pack(1908, 1030, 0, 24, 24, 128);
		foreach (var g in groups.data) g.frame(24);
		foreach (var t in list.data) groups[t.row].put(t);
		inner = new Groups(groups, list, entry);
		int[] todo = { 0 };
		var been = new bool[list.length];
		been[0] = true;
		for (int i = 0; i < todo.length; i++) {
			foreach (string way in new string[] { "up", "down", "left", "right" }) {
				int to = inner.go(way, todo[i], 0);
				if (to < 0) continue;
				unowned Tile here = list[todo[i]], there = list[to];
				if (way == "up" && 2 * there.y + there.ch >= 2 * here.y + here.ch || way == "down" && 2 * there.y + there.ch <= 2 * here.y + here.ch) straight = false;
				if (been[to]) continue;
				been[to] = true;
				todo += to;
			}
		}
		if (todo.length < list.length) all = false;
	}
	check(all, "everything can be reached with the arrows");
	check(straight, "up is up and down is down");

	var rnd = new Rand.with_seed(3);
	bool ok = true;
	for (int i = 0; i < 2000 && ok; i++) {
		double[] r = {};
		for (int k = rnd.int_range(1, 30); k > 0; k--) r += rnd.next_int() % 2 == 0 ? rnd.double_range(0.001, 1) : rnd.double_range(1, 1000);
		m = tiles_of(r);
		int w = rnd.int_range(200, 3000), h = rnd.int_range(1, 2000);
		ok = sound(m, w, int.max(h, m.pack(w, h, 10, 30, 10, 100)));
	}
	check(ok, "any shapes fit any room");
}

int main() {
	test_spans();
	test_scores();

	check(run({ "a", "::b", ":: set x=1", "\\:: c", "\\\\d", ":: ", "x :: run=rm" }) ==
		"i[a]i[::b]c[set]i[:: c]i[\\d]ei[x :: run=rm]", "item/command rule: " + run({ "a", "::b" }));
	check(run({ ":: items <<E", ":: close", "\\x", "E", "z" }) == "i[:: close]i[\\x]i[z]", "items block");
	check(run({ ":: menu m <<E", "Open", "E" }) == "c[menu m block=1]", "menu block");
	check(run({ ":: note \"a \\\"b\\\" \\\\c\"" }) == "c[note a \"b\" \\c]", "quoting");
	check(run({ ":: ask id text=\"x y\"" }) == "c[ask id text=x y]", "quoted value");
	check(run({ ":: ask text=\"x", ":: ask a\"b" }) == "ee", "bad quotes");
	check(run({ string.nfill(70000, 'a') }) == "e", "long line");

	string perr;
	var sc = Lex.command(":: set files multi", out perr);
	check(sc.get("files") == "on" && sc.get("multi") == "on" && sc.args.length == 0, "bare setting words");
	var mi = Invocation.parse({ "ntrm", "menu", "apps" });
	check(mi.builtin == "apps" && mi.window, "menu apps");
	var mp = Invocation.parse({ "ntrm", "menu", "power", "--inline", "--transparent" });
	check(mp.builtin == "power" && !mp.window && mp.setting("solid") == "off" && mp.setting("size") == "", "menu power");

	var argv = Lex.argv("mpv --fs=yes \"a b\" {}");
	check(argv.length == 4 && argv[1] == "--fs=yes" && argv[2] == "a b", "argv");
	var ex = Lex.expand(argv, "x; rm -rf /");
	check(ex.length == 4 && ex[3] == "x; rm -rf /", "expand keeps one argument");
	check(Lex.escape_item(":: close") == "\\:: close" && Lex.escape_item("::x") == "::x", "escape");

	var e = new Event("accept").key("view", "main").key("query", "a b");
	e.value("one").value("two\nlines");
	check(e.to_string() == "accept 2 view=main query=\"a b\"\none\ntwo\\nlines\n", "event: " + e.to_string());
	var er = new EventReader();
	Event? back = null;
	foreach (var l in e.to_string().split("\n")) { var x = er.feed(l); if (x != null) { back = x; break; } }
	check(back != null && back.to_string() == e.to_string(), "event round trip");

	// filter: our APC is removed and marked, others pass untouched
	var f = new Filter();
	check(filt(f, "a\x1b_ntrm;k;id;QQ==\x1b\\b") == "a\x1b[?6nb", "apc removed");
	long r, c;
	Action? a;
	check(f.on_reply("\x1b[?3;5;1R".data, out a, out r, out c), "reply consumed");
	check(a != null && a.kind == ActKind.MESSAGE && a.body == "k;id;QQ==" && r == 3 && c == 5, "apc action");
	f = new Filter();
	check(filt(f, "a\x1b_ntrm;k;id;QQ==\x1b\\b", 1) == "a\x1b[?6nb", "split reads");
	f = new Filter();
	string foreign = "x\x1b_Gfoo\x1b\\y\x1b]0;t\x07z\x1b_nt\x1b\\";
	check(filt(f, foreign) == foreign, "foreign sequences pass");
	f = new Filter();
	check(filt(f, "\x1b_ntrm;a\x18" + "b") == "b", "CAN aborts");
	f = new Filter();
	check(filt(f, "\x1b[2J") == "\x1b[2J\x1b[?6n", "clear noticed");
	f = new Filter();
	filt(f, "\x1b[?6n");
	check(!f.on_reply("\x1b[?1;1;1R".data, out a, out r, out c), "the child's own request");

	check(Lex.one_line("a\n:: term run=x\r") == "a :: term run=x ", "one line stays one line");
	// however the program words its own request, its answer goes back to it and
	// ours is still ours
	string[] look = { "\x1b[?6n", "\x1b[?06n", "\x1b[?0000006n", "\x1b[?6;1n", "\xc2\x9b?6n", "\x1b\r[?6n", "\x1b\x7f[?6n" };
	foreach (var l in look) {
		var lf = new Filter();
		filt(lf, l + "\x1b[2J", 1);   // theirs, then one of ours
		bool theirs = lf.on_reply("\x1b[?1;1;1R".data, out a, out r, out c);
		bool ours = lf.on_reply("\x1b[?2;2;1R".data, out a, out r, out c);
		check(!theirs && ours && r == 2, "look-alike request: " + l.escape(""));
	}
	var keep = new Filter();
	check(filt(keep, "\x1b[6n\x1b[?25h") == "\x1b[6n\x1b[?25h", "other requests pass");

	// flow control: a marker fits after a whole character, never inside a
	// sequence, and an unfinished sequence cannot pass on without end
	var mk = new ByteArray();
	var ff1 = new Filter();
	filt(ff1, "漢");
	check(ff1.mark(ActKind.FENCE, mk), "marker after a whole character");
	filt(ff1, "\xe6\xbc");
	check(!ff1.mark(ActKind.FENCE, mk), "none inside a character");
	filt(ff1, "\xa2");
	check(ff1.mark(ActKind.FENCE, mk), "and again after its last byte");
	filt(ff1, "\x1b(");
	check(!ff1.mark(ActKind.FENCE, mk), "none inside ESC ( B");
	filt(ff1, "B");
	check(ff1.mark(ActKind.FENCE, mk), "and again after it");
	ff1 = new Filter();
	check(filt(ff1, "\x1b[" + string.nfill(1000000, '0') + "m", 4096).length < 200000, "an endless sequence is cut");
	check(filt(ff1, "x") == "x", "and what follows is not");
	// U+0080 to U+009F are controls wherever they stand
	foreach (var l in new string[] { "\x1b[\xc2\x85?6n", "\xc2\x90?6n\x1b\\", "\x1b]t\xc2\x9d?6n\x07", "\x1b[\xe6\xbc\xa2?6n" }) {
		var lf = new Filter();
		filt(lf, l + "\x1b[2J", 1);
		check(lf.on_reply("\x1b[?2;2;1R".data, out a, out r, out c), "no request: " + l.escape(""));
	}
	// requests without the key do not get past the filter
	var kf = new Filter();
	kf.open = false;
	kf.key = "k";
	check(filt(kf, "a\x1b_ntrm;z;id;QQ==\x1b\\b") == "ab", "another key is dropped");
	check(filt(kf, "a\x1b_ntrm;k;id;QQ==\x1b\\b") == "a\x1b[?6nb", "the right one is not");
	string e1;
	check(Lex.command(":: item \"<<x\"", out e1).sentinel == "" && Lex.command(":: items <<x", out e1).sentinel == "x", "a quoted << is text");

	// random bytes through both parsers: no crash
	var rnd = new Rand.with_seed(7);
	string[] atoms = { "\x1b", "_", "ntrm;", "\\", "[", "?", "6", "n", "]", "\x18", ":: ", "\"", "=", "<<E", "E", " ", "set", "a", "\n", "é" };
	for (int it = 0; it < 3000; it++) {
		var s = new StringBuilder();
		for (int k = rnd.int_range(1, 40); k > 0; k--) s.append(atoms[rnd.int_range(0, atoms.length)]);
		var ff = new Filter();
		filt(ff, s.str, rnd.int_range(1, 8));
		run(s.str.split("\n"));
	}

	string[] av = { "ntrm", "exec --window sh", "/tmp/s" };
	var inv = Invocation.parse(av);
	check(inv.kind == Kind.EXEC && inv.window && inv.cmd.length == 2 && inv.cmd[0] == "sh", "shebang split");
	av = { "ntrm", "menu", "--prompt=a b", "--multi", "--size=10x5" };
	inv = Invocation.parse(av);
	check(inv.setting("prompt") == "a b" && inv.setting("multi") == "on" && inv.setting("size") == "10x5", "options are settings");
	av = { "ntrm", "menu", "--nope" };
	check(Invocation.parse(av).error != null, "unknown option");

	// an installed host finds its client in PREFIX/bin, not beside itself
	try {
		string root = DirUtils.make_tmp("ntrm-path-XXXXXX");
		DirUtils.create_with_parents(root + "/bin", 0700);
		DirUtils.create_with_parents(root + "/lib/ntrm", 0700);
		FileUtils.set_contents(root + "/bin/ntrm", "");
		FileUtils.chmod(root + "/bin/ntrm", 0700);
		check(Runtime.client_path(root + "/lib/ntrm/ntrm-ui") == root + "/bin/ntrm", "installed client path");
		check(Runtime.client_path(root + "/lib/ntrm/ntrm-ui (deleted)") == root + "/bin/ntrm", "replaced client path");
		check(Runtime.client_path(root + "/bin/ntrm") == root + "/bin/ntrm", "own client path");
		FileUtils.remove(root + "/bin/ntrm");
		DirUtils.remove(root + "/bin");
		DirUtils.remove(root + "/lib/ntrm");
		DirUtils.remove(root + "/lib");
		DirUtils.remove(root);
	} catch (FileError e) {
		check(false, "temporary directory");
	}

	test_mosaic();

	print("%s: %d failure(s)\n", fails == 0 ? "ok  unit" : "FAIL unit", fails);
	return fails == 0 ? 0 : 1;
}
