// ntrm-ui: the windows and terminals. Started by `ntrm'.

// GTK 4.24 numbers its frame timings one behind, and reports its own slip as
// these warnings (gtk commit fee77834, not in 4.24.1). They concern frame
// statistics only and no program can prevent them: drop exactly those, unless
// G_MESSAGES_DEBUG asks for everything. GTK logs structured, so this has to be
// the log writer: a log handler never sees them.
private LogWriterOutput gdk_log(LogLevelFlags level, LogField[] fields) {
	if (Environment.get_variable("G_MESSAGES_DEBUG") == null)
		foreach (unowned LogField f in fields)
			// (a length below zero means the value is a plain string)
			if (f.key == "MESSAGE" && f.length < 0 && ((string) f.value).contains("gdk_frame_timings_"))
				return LogWriterOutput.HANDLED;
	return Log.writer_default(level, fields);
}

int main(string[] args) {
	var inv = Invocation.parse(args);
	if (inv.error != null) {
		stderr.printf("ntrm: %s\n", inv.error);
		return 2;
	}
	Posix.signal(Posix.Signal.PIPE, Posix.SIG_IGN);
	Env.prepare();
	Environment.set_prgname("ntrm");
	Log.set_writer_func(gdk_log);
	if (!Gtk.init_check()) {
		stderr.printf("ntrm: cannot open the display\n");
		return 2;
	}
	x_program_class(Gdk.Display.get_default(), "ntrm");
	prefer_dark();
	Config.load_css();
	var config = new Config();
	config.load();

	var loop = new MainLoop();
	var win = new Frame(inv, config, loop);
	if (!win.start()) return win.status != 0 ? win.status : 127;
	// signals end us cleanly, so the registry is left empty
	Sys.on_signal(Posix.Signal.INT);
	Sys.on_signal(Posix.Signal.TERM);
	Sys.on_signal(Posix.Signal.HUP);
	Timeout.add(200, () => {
		int sig = Sys.got_signal();
		if (sig != 0) win.quit(128 + sig);
		return true;
	});
	loop.run();
	return win.status;
}

[CCode (cname = "nt_prefer_dark")]
extern void prefer_dark();
