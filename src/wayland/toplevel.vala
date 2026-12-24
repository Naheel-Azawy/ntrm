// The C side is toplevel.c.
namespace Wl {
	[CCode (cname = "ntrm_toplevels")]
	public extern int list();
	[CCode (cname = "ntrm_toplevel_title")]
	public extern unowned string title(int i);
	[CCode (cname = "ntrm_toplevel_app_id")]
	public extern unowned string app_id(int i);
	[CCode (cname = "ntrm_toplevel_activate")]
	public extern void activate(int i);
}
