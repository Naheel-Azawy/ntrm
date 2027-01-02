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
	private bool alike = true;         // all of one shape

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
			if (t.w != this.tiles[0].w || t.h != this.tiles[0].h) this.alike = false;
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

	// rows of about the same width, or those of a grid
	private void share(int rows) {
		if (this.alike) {
			int per_row = (this.tiles.length + rows - 1) / rows;
			for (int i = 0; i < this.tiles.length; i++) this.tiles[i].row = i / per_row;
			return;
		}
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

// A group, which is packed as one tile: in its frame, everything is where it
// really is
public class GroupTile : Tile {
	public double wide;    // `size=' of the group: what its items are placed in
	public double high;
	public int fx;
	public int fy;
	public int fw;
	public int fh;

	public GroupTile(double wide, double high) {
		this.w = this.wide = wide;
		this.h = this.high = high;
	}

	// once packed: the room `below' the frame is for the name
	public void frame(int below) {
		double s = double.min(this.cw / this.wide, (this.ch - below) / this.high);
		this.fw = int.max((int) (this.wide * s), 1);
		this.fh = int.max((int) (this.high * s), 1);
		this.fx = this.x + (this.cw - this.fw) / 2;
		this.fy = this.y + this.ch - below - this.fh;
	}

	// `t.cx' and `t.cy' are in the group. The edges are rounded, not the sizes:
	// what touches still does
	public void put(Tile t) {
		double s = this.fw / this.wide;
		int left = edge((t.cx - t.w / 2) * s, this.fw), right = edge((t.cx + t.w / 2) * s, this.fw);
		int top = edge((t.cy - t.h / 2) * s, this.fh), bottom = edge((t.cy + t.h / 2) * s, this.fh);
		t.x = this.fx + int.min(left, this.fw - 1);
		t.y = this.fy + int.min(top, this.fh - 1);
		t.cw = int.max(right - left, 1);
		t.ch = int.max(bottom - top, 1);
	}

	private static int edge(double at, int most) { return ((int) (at + 0.5)).clamp(0, most); }
}

public class Groups {
	public GenericArray<GroupTile> groups;
	public GenericArray<Tile> tiles;      // `row' is the group; those of a group are from the lowest to the highest
	public int[] entry;                   // the tile of each group that is meant by it, or -1

	public Groups(GenericArray<GroupTile> groups, GenericArray<Tile> tiles, int[] entry) {
		this.groups = groups;
		this.tiles = tiles;
		this.entry = entry;
	}

	// As Mosaic.go(), to what is nearest on that side
	public int go(string way, int at, int page) {
		int i = 0, n = this.tiles.length;
		while (i < n && this.tiles[i].at != at) i++;
		if (i == n) return -1;
		switch (way) {
		case "first": return this.tiles[this.enter(0)].at;
		case "last":  return this.tiles[this.enter(this.groups.length - 1)].at;
		}
		int to = i;
		do {
			int next = this.beside(to, way);
			if (next < 0) break;
			to = next;
		} while (way.has_prefix("page-") && (this.tiles[to].y - this.tiles[i].y).abs() < page - this.tiles[to].ch);
		return to == i ? -1 : this.tiles[to].at;
	}

	private int enter(int g) {
		if (this.entry[g] >= 0) return this.entry[g];
		for (int i = 0; i < this.tiles.length; i++) if (this.tiles[i].row == g) return i;
		return 0;
	}

	private int beside(int i, string way) {
		unowned Tile from = this.tiles[i];
		bool across = way == "left" || way == "right";
		int d = way == "left" || way.has_suffix("up") ? -1 : 1;
		for (int k = i + d; across && k >= 0 && k < this.tiles.length && this.tiles[k].row == from.row; k += d) {
			// one right over another has no side: they follow each other
			if (same(this.tiles[k], from)) return k;
		}
		int best = -1;
		double least = double.MAX;
		for (int k = 0; k < this.tiles.length; k++) {
			unowned Tile t = this.tiles[k];
			if (t.row != from.row || same(t, from)) continue;
			double ahead = d * (across ? middle(t.x, t.cw) - middle(from.x, from.cw) : middle(t.y, t.ch) - middle(from.y, from.ch));
			double aside = (across ? middle(t.y, t.ch) - middle(from.y, from.ch) : middle(t.x, t.cw) - middle(from.x, from.cw)).abs();
			int past = across ? apart(t.x, t.cw, from.x, from.cw) : apart(t.y, t.ch, from.y, from.ch);
			int off = across ? apart(t.y, t.ch, from.y, from.ch) : apart(t.x, t.cw, from.x, from.cw);
			bool beyond = past > -EDGE, facing = off < -EDGE;
			// what is only to the side of it is not that way. What is over it, or
			// across a corner, is if it is more that way than to the side, or nearly
			if (ahead <= 0 || (!beyond && !facing) || (!(beyond && facing) && ahead < aside / 2)) continue;
			double cost = ahead + 3 * int.max(0, off) + aside / 8 - (k == this.entry[t.row] ? EDGE : 0);
			if (cost < least) {
				least = cost;
				best = k;
			}
		}
		return best >= 0 ? best : this.next_group(from, across, d);
	}

	// Into the group on that side, or from the end of a row into the next row, at
	// what is nearest to where it came from
	private int next_group(Tile from, bool across, int d) {
		unowned GroupTile mine = this.groups[from.row];
		double x = middle(from.x, from.cw), y = middle(from.y, from.ch);
		int n = this.groups.length, to = -1, best = -1;
		double least = double.MAX;
		if (across && n > 1) to = (from.row + d + n) % n;
		for (int g = 0; !across && g < n; g++) {
			unowned GroupTile t = this.groups[g];
			if (t.row != mine.row + d) continue;
			double off = 1000 * outside(x, t.fx, t.fw) + (middle(t.fx, t.fw) - middle(mine.fx, mine.fw)).abs();
			if (off < least) {
				least = off;
				to = g;
			}
		}
		if (to < 0) return -1;
		unowned GroupTile there = this.groups[to];
		y = there.fy + (y - mine.fy) * there.fh / mine.fh;
		least = double.MAX;
		for (int k = 0; k < this.tiles.length; k++) {
			unowned Tile t = this.tiles[k];
			if (t.row != to) continue;
			int deep = across ? t.x - there.fx : t.y - there.fy;
			if (d < 0) deep = across ? there.fx + there.fw - t.x - t.cw : there.fy + there.fh - t.y - t.ch;
			double cost = deep + 3 * (across ? outside(y, t.y, t.ch) : outside(x, t.x, t.cw)) - (k == this.entry[to] ? EDGE : 0);
			// (the last of those at one place is over the others)
			if (cost <= least) {
				least = cost;
				best = k;
			}
		}
		return best;
	}

	private const int EDGE = 4;   // what is no more than this is rounding

	private static double middle(int at, int length) { return at + length / 2.0; }

	// how far a point is from a stretch
	private static double outside(double at, int from, int length) {
		return double.max(0, double.max(from - at, at - from - length));
	}

	private static bool same(Tile a, Tile b) {
		return (2 * a.x + a.cw - 2 * b.x - b.cw).abs() <= 4 && (2 * a.y + a.ch - 2 * b.y - b.ch).abs() <= 4;
	}

	// the room between two stretches, or less than 0 if they overlap
	private static int apart(int a, int a_long, int b, int b_long) {
		return int.max(a - b - b_long, b - a - a_long);
	}
}
