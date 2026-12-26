/* Large PNG files, scaled down while they are read.
 *
 * GdkPixbuf unpacks a PNG in full and scales it afterwards. PNG compresses a
 * plain area about 1000 to 1, so a file of 2 MB can take gigabytes that way.
 * Here one row is held at a time, and each is averaged into the result. */
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <png.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <gdk-pixbuf/gdk-pixbuf.h>
#include <gio/gio.h>

/* everything that has to be released, also after libpng's longjmp */
struct job {
	FILE        *f;
	png_structp  png;
	png_infop    info;
	png_bytep    row;     /* one row of the file */
	float       *across;  /* that row, averaged to the width of the result */
	float       *sum;     /* the result's row being gathered */
	GdkPixbuf   *out;
};

static void quiet(png_structp png, png_const_charp msg) { (void) png; (void) msg; }
static void fail(png_structp png, png_const_charp msg) { (void) msg; longjmp(png_jmpbuf(png), 1); }

/* Averages W pixels to OW <= W. A pixel across a border counts in part on both
 * sides. Four channels are colour times alpha, and alpha. */
static void average_row(const guchar *p, guint32 w, float *o, int ow, int ch) {
	const double step = (double) w / ow;
	for (int x = 0; x < ow; x++, o += ch) {
		double a = x * step, b = x + 1 == ow ? w : (x + 1) * step;
		guint32 i = (guint32) a, last = (guint32) ceil(b);
		double s[4] = { 0, 0, 0, 0 };
		if (last > w) last = w;
		for (; i < last; i++) {
			double part = 1;
			if (i < a) part -= a - i;
			if (i + 1 > b) part -= i + 1 - b;
			const guchar *q = p + (size_t) i * ch;
			double k = ch == 4 ? part * q[3] / 255.0 : part;
			s[0] += k * q[0];
			s[1] += k * q[1];
			s[2] += k * q[2];
			s[3] += k;
		}
		for (int c = 0; c < ch; c++) o[c] = (float) (s[c] / (b - a));
	}
}

static guchar byte(double v) { return v <= 0 ? 0 : v >= 255 ? 255 : (guchar) (v + 0.5); }

static void put_row(const float *s, guchar *d, int ow, int ch, double rows) {
	for (int x = 0; x < ow; x++, s += ch, d += ch) {
		double k = ch == 4 ? s[3] : rows;   /* what the colours are weighted by */
		for (int c = 0; c < 3; c++) d[c] = k > 0 ? byte(s[c] / k) : 0;
		if (ch == 4) d[3] = byte(s[3] / rows * 255);
	}
}

static gboolean decode(struct job *j, int side, gint64 most_pixels, gint64 whole_pixels,
                       GCancellable *cancel, gboolean *whole) {
	if (setjmp(png_jmpbuf(j->png))) return FALSE;
	png_init_io(j->png, j->f);
	png_read_info(j->png, j->info);
	guint32 w = png_get_image_width(j->png, j->info), h = png_get_image_height(j->png, j->info);
	if (w == 0 || h == 0 || (gint64) w * h > most_pixels) return FALSE;
	if (png_get_interlace_type(j->png, j->info) != PNG_INTERLACE_NONE) {
		if ((gint64) w * h <= whole_pixels) {
			*whole = TRUE;
			return FALSE;
		}
		/* its first pass is the picture at an eighth of the size, and the
		 * others would have to be kept in full: that pass is enough */
		w = (w + 7) / 8;
		h = (h + 7) / 8;
	}
	png_set_scale_16(j->png);
	png_set_expand(j->png);
	png_set_gray_to_rgb(j->png);
	png_read_update_info(j->png, j->info);
	const int ch = png_get_channels(j->png, j->info);
	if ((ch != 3 && ch != 4) || png_get_bit_depth(j->png, j->info) != 8) return FALSE;

	double k = MIN(1.0, (double) side / MAX(w, h));
	int ow = CLAMP((int) (w * k + 0.5), 1, side), oh = CLAMP((int) (h * k + 0.5), 1, side);
	size_t n = (size_t) ow * ch;
	j->row = malloc(png_get_rowbytes(j->png, j->info));
	j->across = malloc(n * sizeof(float));
	j->sum = calloc(n, sizeof(float));
	j->out = gdk_pixbuf_new(GDK_COLORSPACE_RGB, ch == 4, 8, ow, oh);
	if (j->row == NULL || j->across == NULL || j->sum == NULL || j->out == NULL) return FALSE;
	guchar *px = gdk_pixbuf_get_pixels(j->out);
	const int stride = gdk_pixbuf_get_rowstride(j->out);

	const double step = (double) h / oh;
	int y = 0;                 /* row of the result */
	for (guint32 i = 0; i < h; i++) {
		if ((i & 15) == 0 && cancel != NULL && g_cancellable_is_cancelled(cancel)) return FALSE;
		png_read_row(j->png, j->row, NULL);
		average_row(j->row, w, j->across, ow, ch);
		double from = i;
		for (;;) {
			double end = y + 1 == oh ? h : (y + 1) * step;
			float part = (float) (MIN(end, i + 1.0) - from);
			for (size_t c = 0; c < n; c++) j->sum[c] += part * j->across[c];
			if (end > i + 1.0) break;
			put_row(j->sum, px + (size_t) y * stride, ow, ch, end - y * step);
			memset(j->sum, 0, n * sizeof(float));
			from = end;
			if (++y == oh) return TRUE;
			if (from >= i + 1.0) break;
		}
	}
	return y == oh;
}

/* PATH within SIDE x SIDE, or NULL. WHOLE is set if it is interlaced and has
 * at most WHOLE_PIXELS: it is then for GdkPixbuf to decode. */
GdkPixbuf *nt_png_scaled(const char *path, int side, gint64 most_pixels, gint64 whole_pixels,
                         GCancellable *cancel, gboolean *whole) {
	struct job j;
	struct stat st;
	memset(&j, 0, sizeof j);
	*whole = FALSE;
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
	if (fd < 0) return NULL;
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || (j.f = fdopen(fd, "rb")) == NULL) {
		close(fd);
		return NULL;
	}
	gboolean ok = FALSE;
	j.png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, fail, quiet);
	if (j.png != NULL) j.info = png_create_info_struct(j.png);
	if (j.info != NULL) ok = decode(&j, side, most_pixels, whole_pixels, cancel, whole);
	if (j.png != NULL) png_destroy_read_struct(&j.png, &j.info, NULL);
	fclose(j.f);
	free(j.row);
	free(j.across);
	free(j.sum);
	if (!ok) g_clear_object(&j.out);
	return j.out;
}
