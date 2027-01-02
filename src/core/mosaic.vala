// Where the pictures of `layout=mosaic' go: rows of different shapes, as large
// as the room allows. Only arithmetic, nothing of GTK.

public class Tile {
	public int at;              // its place in the list
	public double w = 0;        // `size=', or 0
	public double h = 0;
	public double ratio = 1;    // its shape where there is no size
	public bool placed = false; // `pos=': the middle of it is at cx, cy
	public double cx = 0;
	public double cy = 0;

	// what was found: the cell, with the room around the picture
	public int row;
	public int x;
	public int y;
	public int cw;
	public int ch;
}

public class Mosaic {
	public const int MOST = 100000;    // of a size or a position
	public GenericArray<Tile> tiles;   // after pack(): in the order they are seen
	private double tall = 0;           // the height the others are relative to
	private double low = double.MAX;
	private double total = 0;
	private bool spatial;

	public Mosaic(owned GenericArray<Tile> list) {
		this.tiles = (owned) list;
		this.spatial = this.tiles.length > 0;
		foreach (unowned Tile t in this.tiles.data) {
			this.tall = double.max(this.tall, t.h);
			if (!t.placed) this.spatial = false;
		}
		if (this.tall <= 0) this.tall = 1000;
		foreach (unowned Tile t in this.tiles.data) {
			if (t.h <= 0) {
				t.h = this.tall;
				t.w = t.h * t.ratio;
			} else {
				// small ones are still told apart
				double f = double.max(1.5 - t.h / this.tall / 2, this.tall / 4 / t.h);
				t.w *= f;
				t.h *= f;
			}
			// room to see it, and for its name
			t.h = double.max(t.h, t.w / 4);
			t.w = double.max(t.w, t.h * 0.4);
			this.low = double.min(this.low, t.h);
			this.total += t.w;
		}
	}

	// `WxH' or `X,Y'
	public static bool pair(string s, string between, int least, out int a, out int b) {
		a = b = 0;
		var p = s.split(between);
		if (p.length == 2 && int.try_parse(p[0], out a, null, 10) && int.try_parse(p[1], out b, null, 10) &&
			a >= least && a <= MOST && b >= least && b <= MOST) return true;
		a = b = 0;
		return false;
	}

	// Every cell has `pad_w' and `pad_h' around its picture. A picture of the
	// full height is at least `least' high: what then does not fit in `height'
	// goes on below it. Returns the height of it all
	public int pack(int width, int height, int pad_w, int pad_h, int gap, double least) {
		int n = this.tiles.length;
		if (n == 0) return 0;
		width = int.max(width - 2 * gap, pad_w + 1);
		if (this.spatial) this.tiles.sort_with_data((a, b) => a.cy != b.cy ? (a.cy < b.cy ? -1 : 1) : a.at - b.at);

		// the number of rows that makes them largest
		double scale = least / this.tall;
		int rows = 0;
		for (int r = 1; r <= n && r * (pad_h + gap + this.low * scale) + gap <= height; r++) {
			double s = this.fit(r, width, height, pad_w, pad_h, gap);
			if (s > scale || (rows == 0 && s == scale)) {
				scale = s;
				rows = r;
			}
		}
		if (rows > 0) {
			this.share(rows);
		} else {
			int row = 0, x = 0;
			foreach (unowned Tile t in this.tiles.data) {
				int w = int.min((int) (t.w * scale) + pad_w, width);
				if (x > 0 && x + w > width) {
					row++;
					x = 0;
				}
				t.row = row;
				x += w + gap;
			}
		}

		int y = gap;
		for (int from = 0, to = 0; from < n; from = to) {
			int wide = -gap, high = 0;
			for (to = from; to < n && this.tiles[to].row == this.tiles[from].row; to++) {
				unowned Tile t = this.tiles[to];
				double s = double.min(scale, (width - pad_w) / t.w);
				t.cw = (int) (t.w * s) + pad_w;
				t.ch = (int) (t.h * s) + pad_h;
				wide += t.cw + gap;
				high = int.max(high, t.ch);
			}
			if (this.spatial) this.by_side(from, to);
			int x = gap + (width - wide) / 2;
			for (int i = from; i < to; i++) {
				unowned Tile t = this.tiles[i];
				t.x = x;
				t.y = y + high - t.ch;   // the names of a row are on one line
				x += t.cw + gap;
			}
			y += high + gap;
		}
		if (y < height) foreach (unowned Tile t in this.tiles.data) t.y += (height - y) / 2;
		return y;
	}

	// rows of about the same width
	private void share(int rows) {
		double before = 0;
		foreach (unowned Tile t in this.tiles.data) {
			t.row = int.min(rows - 1, (int) ((before + t.w / 2) / this.total * rows));
			before += t.w;
		}
	}

	// the largest scale at which so many rows fit
	private double fit(int rows, int width, int height, int pad_w, int pad_h, int gap) {
		this.share(rows);
		int n = this.tiles.length, used = 0;
		double scale = double.MAX, high = 0;
		for (int from = 0, to = 0; from < n; from = to) {
			double w = 0, h = 0;
			for (to = from; to < n && this.tiles[to].row == this.tiles[from].row; to++) {
				w += this.tiles[to].w;
				h = double.max(h, this.tiles[to].h);
			}
			scale = double.min(scale, (width - (to - from) * (pad_w + gap) + gap) / w);
			high += h;
			used++;
		}
		return double.min(scale, (height - used * (pad_h + gap) - gap) / high);
	}

	private void by_side(int from, int to) {
		var row = new GenericArray<Tile>();
		for (int i = from; i < to; i++) row.add(this.tiles[i]);
		row.sort_with_data((a, b) => a.cx != b.cx ? (a.cx < b.cx ? -1 : 1) : a.at - b.at);
		for (int i = from; i < to; i++) this.tiles[i] = row[i - from];
	}

	// From one item to another: `up', `down', `left', `right', `first', `last',
	// or a page of this height. -1: there is none
	public int go(string way, int at, int page) {
		int n = this.tiles.length, i = 0;
		while (i < n && this.tiles[i].at != at) i++;
		if (i == n) return -1;
		switch (way) {
		case "left":  return this.tiles[(i + n - 1) % n].at;
		case "right": return this.tiles[(i + 1) % n].at;
		case "first": return this.tiles[0].at;
		case "last":  return this.tiles[n - 1].at;
		}
		int d = way.has_suffix("up") ? -1 : 1;
		int to = i;
		do {
			int next = this.beside(to, d);
			if (next < 0) break;
			to = next;
		} while (way.has_prefix("page-") && (this.tiles[to].y - this.tiles[i].y).abs() < page - this.tiles[to].ch);
		return to == i ? -1 : this.tiles[to].at;
	}

	// the nearest in the row above or below
	private int beside(int i, int d) {
		unowned Tile from = this.tiles[i];
		int best = -1, least = int.MAX;
		for (int k = i + d; k >= 0 && k < this.tiles.length; k += d) {
			unowned Tile t = this.tiles[k];
			if (t.row == from.row) continue;
			if (best >= 0 && t.row != this.tiles[best].row) break;
			int off = (2 * t.x + t.cw - 2 * from.x - from.cw).abs();
			if (off < least) {
				least = off;
				best = k;
			}
		}
		return best;
	}
}
