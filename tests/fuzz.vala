// libFuzzer entry for everything that reads untrusted bytes: `make fuzz'.
// The first byte picks the reader, the rest is its input.

class Discard : Sink {
	public override void item(string t) {}
	public override void command(Cmd c, GenericArray<string>? b) {
		Lex.argv(c.get("run"));
		Lex.expand(Lex.argv(c.get("preview")), c.get("value"));
	}
	public override void error(string m, int l) {}
}

[CCode (cname = "LLVMFuzzerTestOneInput")]
public int fuzz_one(uint8* data, size_t len) {
	if (len < 2) return 0;
	uint8 what = data[0] % 4;
	uint8* p = data + 1;
	size_t n = len - 1;
	if (what == 0) {           // the escape filter, in uneven chunks
		var f = new Filter();
		var o = new ByteArray();
		size_t step = 1 + data[len - 1] % 17;
		for (size_t i = 0; i < n; i += step) {
			f.filter(p + i, size_t.min(step, n - i), o);
			if (p[i] % 7 == 0) f.mark(ActKind.FENCE, o);
			if (p[i] % 11 == 0) {
				Action? a;
				long r, c;
				unowned uint8[] d = (uint8[]) (p + i);
				d.length = (int) size_t.min(step, n - i);
				f.on_reply(d, out a, out r, out c);
			}
		}
		return 0;
	}
	if (what == 3) {           // image headers
		string path = "/dev/shm/ntrm-fuzz-%d".printf((int) Posix.getpid());
		var f = FileStream.open(path, "w");
		if (f != null) {
			unowned uint8[] d = (uint8[]) p;
			d.length = (int) n;
			f.write(d);
			f = null;
			int w, h;
			image_size(path, out w, out h);
		}
		return 0;
	}
	var copy = new uint8[n + 1];
	Memory.copy(copy, p, n);
	string text = (string) copy;
	if (what == 1) {           // protocol lines
		var sink = new Discard();
		var parser = new Parser(sink);
		foreach (unowned string l in text.split("\n")) parser.feed(l);
	} else {                   // events
		var r = new EventReader();
		foreach (unowned string l in text.split("\n")) {
			var e = r.feed(l);
			if (e != null) e.to_string();
		}
	}
	return 0;
}
