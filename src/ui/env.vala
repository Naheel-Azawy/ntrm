// Keep the process small: no GL unless asked for (GSK_RENDERER, or make GPU=1),
// one malloc arena. What we change is recorded so that children get the
// environment we were given.

namespace Env {
	[CCode (cname = "mallopt", cheader_filename = "malloc.h")]
	private extern int mallopt(int param, int value);

	public void prepare() {
		mallopt(-8, 2); // M_ARENA_MAX
#if !GPU
		if (Environment.get_variable("GSK_RENDERER") != null) return;
		bool old = Gtk.get_major_version() == 4 && Gtk.get_minor_version() < 16;
		string gl = old ? "GDK_DEBUG" : "GDK_DISABLE";
		string[] saved = {};
		string? was = Environment.get_variable(gl);
		saved += was == null ? gl : gl + "=" + was;
		saved += "GSK_RENDERER";
		Environment.set_variable("NTRM_SAVED_ENV", string.joinv("\x1f", saved), true);
		Environment.set_variable(gl, (was != null ? was + "," : "") + (old ? "gl-disable" : "gl"), true);
		Environment.set_variable("GSK_RENDERER", "cairo", true);
#endif
	}
}
