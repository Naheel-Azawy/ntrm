// Decoding of image files. They are not trusted: a small file can declare any
// number of pixels, so memory is bounded by the format, not by the file's size

extern Gdk.Pixbuf? nt_png_scaled(string path, int side, int64 most_pixels, int64 whole_pixels,
	Cancellable? cancel, out bool whole);

delegate void ImageDone(Gdk.Pixbuf? pb);

class ImageJob {
	public string path;
	public Cancellable cancel = new Cancellable();
	public Gdk.Pixbuf? result = null;
	public ImageDone? done;
}

namespace Images {
	private const int64 M = 1000 * 1000;
	private const int64 MOST       = 1000 * M;  // bounds the time, not the memory
	private const int64 MOST_WHOLE = 64 * M;    // formats that are unpacked in full
	private const int64 MOST_GIF   = 25 * M;    // the same, and slow
	private const int64 LARGE      = 16 * M;    // one at a time, off the main thread
	private const int64 MAX_FILE   = 64 * 1024 * 1024;
	public const int MAX_SIDE = 4096;

	private Mutex large;

	private unowned Gdk.PixbufFormat? info(string path, int64 most_bytes, out int64 pixels, out int side) {
		pixels = 0;
		side = 0;
		Posix.Stat st;
		if (Posix.stat(path, out st) != 0 || !Posix.S_ISREG(st.st_mode) || st.st_size > most_bytes) return null;
		int w, h;
		unowned Gdk.PixbufFormat? fmt = Gdk.Pixbuf.get_file_info(path, out w, out h);
		pixels = (int64) w * h;
		side = int.max(w, h);
		return fmt;
	}

	// At most SIDE pixels wide and high; FIT: also enlarged to that. Any thread
	public Gdk.Pixbuf? decode(string path, int side, bool fit, int64 most_bytes, Cancellable? cancel = null) {
		int64 pixels;
		int own;
		unowned Gdk.PixbufFormat? fmt = info(path, most_bytes, out pixels, out own);
		if (fmt == null) return null;
		string name = fmt.get_name();
		bool svg = name == "svg";   // drawn at the size asked for
		bool one = !svg && pixels > LARGE;
		if (one) large.lock();
		Gdk.Pixbuf? pb = null;
		if (cancel == null || !cancel.is_cancelled()) {
			bool whole = true;
			if (name == "png" && own > side && pixels > 4 * M)
				pb = nt_png_scaled(path, side, MOST, MOST_WHOLE, cancel, out whole);
			// a JPEG is decoded at about the size asked for
			int64 most = name == "jpeg" ? MOST : name == "gif" ? MOST_GIF : MOST_WHOLE;
			if (whole && (svg || pixels <= most)) {
				try {
					pb = fit || own > side ? new Gdk.Pixbuf.from_file_at_size(path, side, side) :
						new Gdk.Pixbuf.from_file(path);
				} catch (Error e) {
					pb = null;
				}
			}
		}
		if (one) large.unlock();
		return pb;
	}

	// For showing: DONE gets the picture, or null. A large one is decoded in a
	// thread, and DONE then runs later, unless the job is cancelled before
	internal ImageJob? load(string path, owned ImageDone done) {
		int64 pixels;
		int own;
		unowned Gdk.PixbufFormat? fmt = info(path, MAX_FILE, out pixels, out own);
		if (fmt == null || !(fmt.get_name() in new string[] { "png", "jpeg", "gif", "webp", "bmp", "svg" })) {
			done(null);
			return null;
		}
		if (pixels <= LARGE || fmt.get_name() == "svg") {
			done(upright(decode(path, MAX_SIDE, false, MAX_FILE)));
			return null;
		}
		var job = new ImageJob();
		job.path = path;
		job.done = (owned) done;
		try {
			new Thread<void>.try("image", () => {
				job.result = upright(decode(job.path, MAX_SIDE, false, MAX_FILE, job.cancel));
				GLib.Idle.add(() => {
					// let go of the caller's widgets here: the thread may be
					// the last to drop the job
					var f = (owned) job.done;
					job.done = null;
					if (!job.cancel.is_cancelled()) f(job.result);
					job.result = null;
					return false;
				});
			});
		} catch (Error e) {
			var f = (owned) job.done;
			job.done = null;
			f(null);
			return null;
		}
		return job;
	}

	private Gdk.Pixbuf? upright(Gdk.Pixbuf? pb) {
		return pb == null ? null : (pb.apply_embedded_orientation() ?? pb);
	}
}
