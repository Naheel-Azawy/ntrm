// The terminal's output filter (from gtrm): removes `ESC _ ntrm;...ESC \'
// and notes what else matters to elements (clear, reset, screen switches).
//
// vte_terminal_feed() is asynchronous, but VTE answers requests in stream
// order: after every action a DECXCPR request (CSI ? 6 n) is injected, and
// the action is run when its answer arrives through "commit".

public enum ActKind { FOREIGN, SYNC, MESSAGE, CLEAR, RESET, SCREEN, FENCE }

public class Action {
	public ActKind kind;
	public string  body      = "";    // MESSAGE: KEY;ID;BASE64
	public bool    alt       = false; // SCREEN: the target screen
	public bool    clear_alt = false; // SCREEN: drop alternate screen elements

	public Action(ActKind k) {
		this.kind = k;
	}
}

public class Filter {
	private const string MARKER     = "\x1b[?6n";
	private const string APC_PREFIX = "ntrm;";
	private const uint   CSI_MAX    = 64;
	// what an unfinished sequence may pass on. No marker fits inside one, so
	// without a limit flow control could be avoided by never ending it
	private const size_t HELD_CSI   = 64 * 1024;
	private const size_t HELD_STR   = Limit.APC;

	private enum S { GROUND, ESC, INT, CSI, STR, STR_ESC, APC_PFX, APC, APC_ESC }

	private S         ps         = S.GROUND;
	private ByteArray seq        = new ByteArray();
	private bool      apc_over   = false;
	private int       missing    = 0;       // bytes the last character still lacks
	private size_t    held       = 0;       // passed on since the sequence began
	private bool      osc        = false;   // the string is an OSC: BEL ends it too
	private bool      after_c2   = false;   // the last byte of text began a C1 control
	private ByteArray? o         = null;
	private Queue<Action> pending = new Queue<Action>();

	// Requests without KEY are dropped unread, unless anyone may send them
	public string key  = "";
	public bool   open = true;

	// Passes the child's output through; what VTE should see is appended.
	public void filter(uint8* p, size_t n, ByteArray out_buf) {
		this.o = out_buf;
		this.parse(p, n);
		this.o = null;
	}

	// a marker may be injected without splitting a sequence or character
	public bool at_boundary() {
		return this.ps == S.GROUND && this.missing == 0;
	}

	// appends a marker for `kind' if possible
	public bool mark(ActKind kind, ByteArray out_buf) {
		if (!this.at_boundary()) return false;
		this.pending.push_tail(new Action(kind));
		out_buf.append(MARKER.data);
		return true;
	}

	// Called with what VTE commits. True if it answers one of our markers
	// (then it must not reach the child); `a' is what that marker stood for,
	// r and c the cursor position, 1-based.
	public bool on_reply(uint8[] d, out Action? a, out long r, out long c) {
		a = null;
		if (!is_xcpr(d, out r, out c) || this.pending.is_empty()) return false;
		var next = this.pending.pop_head();
		if (next.kind == ActKind.FOREIGN) return false;
		a = next;
		return true;
	}

	private static bool is_xcpr(uint8[] d, out long r, out long c) {
		r = 0;
		c = 0;
		if (d.length < 8 || d[0] != 0x1b || d[1] != '[' || d[2] != '?' || d[d.length - 1] != 'R')
			return false;
		long v[3] = { 0, 0, 0 };
		int k = 0;
		for (int i = 3; i < d.length - 1; ++i) {
			if (d[i] == ';') {
				if (++k > 2) return false;
			} else if (d[i] >= '0' && d[i] <= '9') {
				if (v[k] < 100000000) v[k] = v[k] * 10 + (d[i] - '0');
			} else {
				return false;
			}
		}
		if (k != 2) return false;
		r = v[0];
		c = v[1];
		return true;
	}

	private void bytes(uint8* p, size_t n) {
		unowned uint8[] s = (uint8[]) p;
		s.length = (int) n;
		this.o.append(s);
		// is the last character whole? Its first byte says how long it is
		size_t back = 0;
		while (back < n && back < 4 && (p[n - 1 - back] & 0xc0) == 0x80) ++back;
		if (back < n && back < 4) {
			uint8 lead = p[n - 1 - back];
			int len = lead >= 0xf0 ? 4 : lead >= 0xe0 ? 3 : lead >= 0xc0 ? 2 : 1;
			this.missing = int.max(0, len - 1 - (int) back);
		} else {
			this.missing = back < 4 ? int.max(0, this.missing - (int) back) : 0;
		}
	}

	// part of a sequence; past the limit only its last byte still matters
	private void inside(uint8* p, size_t n, bool ended, size_t limit) {
		if (this.held < limit) this.bytes(p, n);
		else if (ended) this.bytes(p + n - 1, 1);
		this.held = ended ? 0 : this.held + n;
	}

	// no array literal: it would be allocated and freed for every byte
	private static void push(ByteArray a, uint8 c) {
		unowned uint8[] b = (uint8[]) (&c);
		b.length = 1;
		a.append(b);
	}

	private void one(uint8 c) {
		push(this.o, c);
		this.missing = 0;   // never called with part of a character
	}

	private void str(string s) {
		this.o.append(s.data);
		this.missing = 0;
	}

	private void act(Action a) {
		this.pending.push_tail(a);
		this.str(MARKER);
	}

	// U+0080 to U+009F, in UTF-8 C2 and that byte: to VTE a control wherever it
	// stands. These begin a sequence, the others end the one they are in
	private static bool starts(uint8 c1) {
		return c1 == 0x90 || c1 == 0x98 || c1 == 0x9b || c1 == 0x9d || c1 == 0x9e || c1 == 0x9f;
	}

	private void control(uint8 c1) {
		this.after_c2 = false;
		this.held = 0;
		this.osc = c1 == 0x9d;
		this.seq.set_size(0);
		this.ps = c1 == 0x9b ? S.CSI : starts(c1) ? S.STR : S.GROUND;
	}

	private void parse(uint8* p, size_t n) {
		size_t i = 0;
		while (i < n) {
			uint8 c = p[i];
			switch (this.ps) {

			case S.GROUND: {
				size_t j = i;
				uint8 c1 = 0;
				while (j < n) {
					uint8 x = p[j];
					if (x == 0x1b) break;
					++j;
					if (x >= 0x90 && x <= 0x9f && starts(x) && (j - 1 > i ? p[j - 2] == 0xc2 : this.after_c2)) {
						c1 = x;
						break;
					}
				}
				if (j > i) {
					this.after_c2 = p[j - 1] == 0xc2;
					this.bytes(p + i, j - i);
				}
				if (c1 != 0) {
					this.control(c1);
				} else if (j < n) {
					this.after_c2 = false;
					this.held = 0;
					this.ps = S.ESC;
					++j;
				}
				i = j;
				break;
			}

			case S.ESC:
				if (c >= 0x80) {
					// ends it, and may be a control itself
					this.one(0x1b);
					this.ps = S.GROUND;
					break;
				}
				++i;
				if (c == '_') {
					this.seq.set_size(0);
					this.ps = S.APC_PFX;
				} else if (c == '[') {
					this.str("\x1b[");
					this.held = 0;
					this.seq.set_size(0);
					this.ps = S.CSI;
				} else if (c == ']' || c == 'P' || c == 'X' || c == '^') {
					this.one(0x1b);
					this.one(c);
					this.osc = c == ']';
					this.held = 0;
					this.after_c2 = false;
					this.ps = S.STR;
				} else if (c == 'c') {
					this.one(0x1b);
					this.one(c);
					this.ps = S.GROUND;
					this.act(new Action(ActKind.RESET));
				} else if (c == 0x1b) {
					this.one(0x1b);
				} else if ((c < 0x20 && c != 0x18 && c != 0x1a) || c == 0x7f) {
					// VTE runs a control here and goes on with the sequence
					this.inside(&c, 1, false, HELD_CSI);
				} else {
					this.one(0x1b);
					this.one(c);
					// `ESC ( B' and its kind: the final byte is still to come
					this.ps = c >= 0x20 && c <= 0x2f ? S.INT : S.GROUND;
				}
				break;

			case S.INT:
				if (c == 0x1b || c >= 0x80) {
					this.ps = S.GROUND;   // aborted, reprocess
					break;
				}
				++i;
				if (c == 0x18 || c == 0x1a || (c >= 0x30 && c != 0x7f)) this.ps = S.GROUND;
				this.inside(&c, 1, this.ps == S.GROUND, HELD_CSI);
				break;

			case S.CSI: {
				// the whole sequence in one go, as far as this read has it
				size_t j = i;
				uint8 fin = 0;
				while (j < n) {
					uint8 x = p[j];
					if (x == 0x1b || x >= 0x80) {
						this.ps = S.GROUND; // aborted, reprocess
						break;
					}
					++j;
					if (x >= 0x40 && x <= 0x7e) {
						this.ps = S.GROUND;
						fin = x;
						break;
					}
					if (x == 0x18 || x == 0x1a) {
						this.ps = S.GROUND;
						break;
					}
					if (x >= 0x20 && x <= 0x3f) this.csi_byte(x);
				}
				if (j > i) this.inside(p + i, j - i, this.ps == S.GROUND, HELD_CSI);
				i = j;
				if (fin != 0) this.csi_done(fin);
				break;
			}

			case S.STR: {
				// OSC, DCS, SOS, PM: pass through, only track the end
				size_t j = i;
				bool ended = false;
				uint8 c1 = 0;
				while (j < n && p[j] != 0x1b) {
					uint8 x = p[j++];
					if (this.after_c2 && x >= 0x80 && x <= 0x9f) c1 = x;
					this.after_c2 = x == 0xc2;
					ended = c1 != 0 || x == 0x18 || x == 0x1a || (this.osc && x == 0x07);
					if (ended) break;
				}
				if (j > i) {
					if (ended && c1 != 0 && this.held >= HELD_STR) {
						uint8 lead = 0xc2;
						this.bytes(&lead, 1);
						this.bytes(&c1, 1);
					} else this.inside(p + i, j - i, ended, HELD_STR);
				}
				if (c1 != 0) {
					this.control(c1);
				} else if (ended) {
					this.after_c2 = false;
					this.ps = S.GROUND;
				} else if (j < n) {
					this.ps = S.STR_ESC;
					++j;
				}
				i = j;
				break;
			}

			case S.STR_ESC:
				if (c == '\\') {
					this.str("\x1b\\");
					++i;
					this.ps = S.GROUND;
				} else {
					this.ps = S.ESC;
				}
				break;

			case S.APC_PFX:
				if (c == APC_PREFIX[(long) this.seq.len]) {
					uint8[] b = { c };
					this.seq.append(b);
					++i;
					if (this.seq.len == APC_PREFIX.length) {
						this.seq.set_size(0);
						this.apc_over = false;
						this.ps = S.APC;
					}
				} else {
					// someone else's APC: VTE gets it untouched
					this.str("\x1b_");
					if (this.seq.len > 0) this.bytes(this.seq.data, this.seq.len);
					this.seq.set_size(0);
					this.osc = false;
					this.held = 0;
					this.after_c2 = false;
					this.ps = S.STR;
				}
				break;

			case S.APC: {
				size_t j = i;
				while (j < n && p[j] != 0x1b && p[j] != 0x18 && p[j] != 0x1a) ++j;
				if (j > i) {
					if (this.seq.len + (j - i) <= Limit.APC) {
						unowned uint8[] s = (uint8[]) (p + i);
						s.length = (int) (j - i);
						this.seq.append(s);
					} else {
						this.apc_over = true;
					}
				}
				if (j < n) {
					if (p[j] == 0x1b) {
						this.ps = S.APC_ESC;
					} else {
						this.seq.set_size(0);
						this.ps = S.GROUND;
					}
					++j;
				}
				i = j;
				break;
			}

			case S.APC_ESC:
				if (c == '\\') {
					++i;
					this.apc_done();
					this.ps = S.GROUND;
				} else {
					this.seq.set_size(0);
					this.ps = S.ESC;
				}
				break;
			}
		}
	}

	// a parameter byte. Leading zeros are dropped, so that padding cannot
	// push a number out of what is kept
	private void csi_byte(uint8 c) {
		uint n = this.seq.len;
		if (c >= '0' && c <= '9' && n > 0 && this.seq.data[n - 1] == '0' &&
		    (n == 1 || this.seq.data[n - 2] < '0' || this.seq.data[n - 2] > '9'))
			this.seq.data[n - 1] = c;
		else if (n < CSI_MAX)
			push(this.seq, c);
	}

	private void apc_done() {
		if (!this.apc_over && this.seq.len > 0) {
			uint8[] z = { 0 };
			this.seq.append(z);
			unowned string body = (string) this.seq.data;
			if (this.open || (this.key != "" && body.has_prefix(this.key + ";"))) {
				var a = new Action(ActKind.MESSAGE);
				a.body = body.dup();
				this.act(a);
			}
		}
		// a large one's memory is not kept
		if (this.seq.len > 256 * 1024) this.seq = new ByteArray();
		this.seq.set_size(0);
	}

	private static bool has_intermediate(string par) {
		for (int i = 0; i < par.length; i++) if (par[i] < '0') return true;
		return false;
	}

	private void csi_done(uint8 fin) {
		// most sequences (colours, cursor moves) are of no interest
		if (fin != 'J' && fin != 'n' && fin != 'h' && fin != 'l') {
			this.seq.set_size(0);
			return;
		}
		push(this.seq, 0);
		string par = ((string) this.seq.data).dup();
		this.seq.set_size(0);

		if (fin == 'J' && (par == "2" || par == "3")) {
			this.act(new Action(ActKind.CLEAR));
		} else if (fin == 'n' && (par == "?6" || par.has_prefix("?6;")) && !has_intermediate(par)) {
			// the child's own request: its answer must reach the child
			this.pending.push_tail(new Action(ActKind.FOREIGN));
		} else if ((fin == 'h' || fin == 'l') && par.has_prefix("?")) {
			foreach (var m in par.substring(1).split(";")) {
				if (m == "1049" || m == "1047" || m == "47") {
					var a = new Action(ActKind.SCREEN);
					a.alt       = fin == 'h';
					a.clear_alt = m != "47";
					this.act(a);
				}
			}
		}
	}
}
