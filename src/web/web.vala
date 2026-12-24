// The web view of `layout=web', a module so that nothing else links WebKit.
// No network, no new windows, no JavaScript; files come only from the view's
// base directory, through the `ntrm:' scheme.

private const string POLICY =
	"<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; " +
	"img-src ntrm: data:; media-src ntrm: data:; font-src ntrm: data:; style-src ntrm: 'unsafe-inline'\">";

private string? root = null;
private WebKit.WebContext context_;
private bool have_context = false;

private void serve(WebKit.URISchemeRequest request) {
	string rel = Uri.unescape_string(request.get_path()) ?? "";
	string? real = Posix.realpath(Path.build_filename(root, rel));
	if (real == null || !real.has_prefix(root + "/") || !FileUtils.test(real, FileTest.IS_REGULAR)) {
		request.finish_error(new IOError.PERMISSION_DENIED("outside the base directory"));
		return;
	}
	try {
		var file = File.new_for_path(real);
		var info = file.query_info("standard::content-type,standard::size", FileQueryInfoFlags.NONE);
		request.finish(file.read(), info.get_size(), ContentType.get_mime_type(info.get_content_type()));
	} catch (Error e) {
		request.finish_error(e);
	}
}

[CCode (cname = "ntrm_web_new")]
public Gtk.Widget ntrm_web_new(string base_dir) {
	root = Posix.realpath(base_dir) ?? "/nonexistent";
	if (!have_context) {
		have_context = true;
		context_ = new WebKit.WebContext();
		context_.register_uri_scheme("ntrm", serve);
	}
	// nothing is kept, and whatever tries the network meets a dead proxy
	var session = new WebKit.NetworkSession.ephemeral();
	session.set_proxy_settings(WebKit.NetworkProxyMode.CUSTOM,
		new WebKit.NetworkProxySettings("http://127.0.0.1:9", null));

	var web = (WebKit.WebView) Object.new(typeof(WebKit.WebView), "web-context", context_, "network-session", session);
	var s = web.get_settings();
	s.enable_javascript = false;
	s.enable_webgl = false;
	s.javascript_can_open_windows_automatically = false;
	s.allow_file_access_from_file_urls = false;
	s.allow_universal_access_from_file_urls = false;
	s.enable_developer_extras = false;
	web.decide_policy.connect((decision, type) => {
		var nav = decision as WebKit.NavigationPolicyDecision;
		if (nav == null) return false;
		string uri = nav.navigation_action.get_request().uri;
		if (type == WebKit.PolicyDecisionType.NAVIGATION_ACTION && (uri.has_prefix("ntrm:") || uri == "about:blank"))
			return false;
		decision.ignore();
		return true;
	});
	// (no `create' handler: WebKit then opens no new windows)
	web.permission_request.connect((r) => {
		r.deny();
		return true;
	});
	return web;
}

[CCode (cname = "ntrm_web_load")]
public void ntrm_web_load(Gtk.Widget web, string html) {
	((WebKit.WebView) web).load_html(POLICY + html, "ntrm:///");
}
