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

	private enum S { GROUND, ESC, CSI, STR, STR_ESC, APC_PFX, APC, APC_ESC }

	private S         ps         = S.GROUND;
	private ByteArray seq        = new ByteArray();
	private bool      apc_over   = false;
	private bool      last_ascii = true;
	private bool      after_c2   = false;   // the last byte of text began a C1 control
	private ByteArray? o         = null;
	private Queue<Action> pending = new Queue<Action>();

	// Passes the child's output through; what VTE should see is appended.
	public void filter(uint8* p, size_t n, ByteArray out_buf) {
		this.o = out_buf;
		this.parse(p, n);
		this.o = null;
	}

	// a marker may be injected without splitting a sequence or character
	public bool at_boundary() {
		return this.ps == S.GROUND && this.last_ascii;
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
		this.last_ascii = p[n - 1] < 0x80;
	}

	private void one(uint8 c) {
		uint8[] b = { c };
		this.o.append(b);
		this.last_ascii = c < 0x80;
	}

	private void str(string s) {
		this.o.append(s.data);
		this.last_ascii = true;
	}

	private void act(Action a) {
		this.pending.push_tail(a);
		this.str(MARKER);
	}

	private void parse(uint8* p, size_t n) {
		size_t i = 0;
		while (i < n) {
			uint8 c = p[i];
			switch (this.ps) {

			case S.GROUND: {
				size_t j = i;
				bool c1_csi = false;
				while (j < n && p[j] != 0x1b) {
					// U+009B is CSI as well, to VTE
					c1_csi = this.after_c2 && p[j] == 0x9b;
					this.after_c2 = p[j] == 0xc2;
					++j;
					if (c1_csi) break;
				}
				if (j > i) this.bytes(p + i, j - i);
				if (c1_csi) {
					this.seq.set_size(0);
					this.ps = S.CSI;
				} else if (j < n) {
					this.after_c2 = false;
					this.ps = S.ESC;
					++j;
				}
				i = j;
				break;
			}

			case S.ESC:
				++i;
				if (c == '_') {
					this.seq.set_size(0);
					this.ps = S.APC_PFX;
				} else if (c == '[') {
					this.str("\x1b[");
					this.seq.set_size(0);
					this.ps = S.CSI;
				} else if (c == ']' || c == 'P' || c == 'X' || c == '^') {
					this.one(0x1b);
					this.one(c);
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
					this.one(c);
				} else {
					this.one(0x1b);
					this.one(c);
					this.ps = S.GROUND;
				}
				break;

			case S.CSI:
				if (c == 0x1b) {
					this.ps = S.GROUND; // aborted, reprocess ESC
				} else {
					++i;
					this.one(c);
					if (c >= 0x40 && c <= 0x7e) {
						this.ps = S.GROUND;
						this.csi_done(c);
					} else if (c == 0x18 || c == 0x1a) {
						this.ps = S.GROUND;
					} else if (c >= 0x20 && c <= 0x3f) {
						this.csi_byte(c);
					}
				}
				break;

			case S.STR: {
				// OSC, DCS, SOS, PM: pass through, only track the end
				size_t j = i;
				while (j < n && p[j] != 0x1b && p[j] != 0x07 && p[j] != 0x18 && p[j] != 0x1a) ++j;
				if (j > i) this.bytes(p + i, j - i);
				if (j < n) {
					if (p[j] == 0x1b) {
						this.ps = S.STR_ESC;
					} else {
						this.one(p[j]);
						this.ps = S.GROUND;
					}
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
		else if (n < CSI_MAX) {
			uint8[] b = { c };
			this.seq.append(b);
		}
	}

	private void apc_done() {
		if (!this.apc_over && this.seq.len > 0) {
			uint8[] z = { 0 };
			this.seq.append(z);
			var a = new Action(ActKind.MESSAGE);
			a.body = ((string) this.seq.data).dup();
			this.act(a);
		}
		this.seq.set_size(0);
	}

	private static bool has_intermediate(string par) {
		for (int i = 0; i < par.length; i++) if (par[i] < '0') return true;
		return false;
	}

	private void csi_done(uint8 fin) {
		uint8[] z = { 0 };
		this.seq.append(z);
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
