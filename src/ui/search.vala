// `:: set search-command=CMD': once the query rests, CMD runs with it and its
// lines join the items, below what the view found itself. There is no shell:
// `{}' in an argument of CMD becomes the query.

class Search : Object {
	private unowned View view;
	private uint timer = 0;
	private uint limit = 0;
	private Cancellable? cancel = null;
	private Subprocess? proc = null;
	private const size_t MOST = 256 * 1024;
	const int LINES = 40;

	public Search(View view) {
		this.view = view;
	}

	public void stop() {
		if (this.timer != 0) Source.remove(this.timer);
		if (this.limit != 0) Source.remove(this.limit);
		this.timer = this.limit = 0;
		if (this.cancel != null) this.cancel.cancel();
		if (this.proc != null) this.proc.force_exit();
		this.cancel = null;
		this.proc = null;
	}

	public void query(string q) {
		if (this.view.get_str("search-command") == "") return;
		this.stop();
		this.view.drop_found();
		if (q.char_count() < 2 || !this.view.may_run()) return;
		// a command line being typed is not something to search for
		string shell = this.view.get_str("shell");
		if (shell != "" && q.has_prefix(shell)) return;
		int delay = int.parse(this.view.get_str("search-delay", "350")).clamp(50, 5000);
		this.timer = Timeout.add(delay, () => {
			this.timer = 0;
			this.start(q);
			return false;
		});
	}

	private void start(string q) {
		string[] argv = Lex.expand(Lex.argv(this.view.get_str("search-command")), q);
		if (argv.length == 0) return;
		try {
			this.proc = new Subprocess.newv(argv, SubprocessFlags.STDOUT_PIPE | SubprocessFlags.STDERR_SILENCE);
		} catch (Error e) {
			this.view.note(e.message, true);
			return;
		}
		this.cancel = new Cancellable();
		// a command that does not end is ended
		this.limit = Timeout.add_seconds(8, () => {
			this.limit = 0;
			this.stop();
			return false;
		});
		this.read.begin(this.proc.get_stdout_pipe(), this.cancel);
	}

	// (read_line_async would take a line of any length into memory)
	private async void read(InputStream pipe, Cancellable mine) {
		int n = 0;
		var line = new StringBuilder();
		size_t total = 0;
		try {
			while (n < LINES && total < MOST) {
				var bytes = yield pipe.read_bytes_async(4096, Priority.LOW, mine);
				if (mine.is_cancelled()) return;
				unowned uint8[] d = bytes.get_data();
				total += d.length;
				// at the end, a last line without a newline still counts
				int count = d.length == 0 ? 1 : d.length;
				for (int i = 0; i < count && n < LINES; i++) {
					uint8 c = d.length == 0 ? (uint8) '\n' : d[i];
					if (c != '\n') {
						if (c != 0 && line.len < Limit.LINE) line.append_c((char) c);
						continue;
					}
					if (line.len > 0) {
						this.view.add_found(this.item(line.str.make_valid()));
						n++;
						line.truncate(0);
					}
				}
				if (d.length == 0) break;
			}
		} catch (Error e) {
			return;
		}
		if (this.cancel == mine) this.stop();
	}

	// a path is shown as its name with the folder below it
	private Item item(string line) {
		var it = new Item();
		it.section = 1;
		it.run = this.view.get_str("search-run");
		it.value = line;
		if (line.has_prefix("/")) {
			it.text = Path.get_basename(line).make_valid();
			it.sub = Path.get_dirname(line).make_valid();
			it.tip = line.make_valid();
			it.icon = "folder";
			if (!FileUtils.test(line, FileTest.IS_DIR)) {
				bool uncertain;
				string type = ContentType.guess(line, null, out uncertain);
				var icon = ContentType.get_icon(type) as ThemedIcon;
				if (icon != null) it.icon = string.joinv(",", icon.get_names());
			}
		} else {
			it.text = line.make_valid();
		}
		return it;
	}
}
