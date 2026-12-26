// Width and height from an image file's header, to reserve the right rows.

bool image_size(string path, out int w, out int h) {
	w = h = 0;
	Posix.Stat st;
	if (Posix.stat(path, out st) != 0 || !Posix.S_ISREG(st.st_mode)) return false;
	var f = FileStream.open(path, "r");
	if (f == null) return false;
	uint8 b[32];
	if (f.read(b) < 26) return false;
	if (b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G') {
		w = (int) ((uint) b[16] << 24 | (uint) b[17] << 16 | (uint) b[18] << 8 | b[19]);
		h = (int) ((uint) b[20] << 24 | (uint) b[21] << 16 | (uint) b[22] << 8 | b[23]);
	} else if (b[0] == 'G' && b[1] == 'I' && b[2] == 'F') {
		w = b[6] | b[7] << 8;
		h = b[8] | b[9] << 8;
	} else if (b[0] == 'B' && b[1] == 'M') {
		w = b[18] | b[19] << 8 | b[20] << 16;
		// (below zero: the rows go from the top down)
		h = (int) (b[22] | b[23] << 8 | b[24] << 16 | (uint) b[25] << 24);
		if (h < 0) h = h == int.MIN ? 0 : -h;
	} else if (b[0] == 'R' && b[1] == 'I' && b[8] == 'W' && b[9] == 'E') {
		if (b[15] == 'X') {
			w = 1 + (b[24] | b[25] << 8 | b[26] << 16);
			h = 1 + (b[27] | b[28] << 8 | b[29] << 16);
		} else if (b[15] == ' ') {
			w = (b[26] | b[27] << 8) & 0x3fff;
			h = (b[28] | b[29] << 8) & 0x3fff;
		} else if (b[15] == 'L') {
			w = 1 + (((b[22] & 0x3f) << 8) | b[21]);
			h = 1 + (((b[24] & 0x0f) << 10) | (b[23] << 2) | (b[22] >> 6));
		}
	} else if (b[0] == 0xff && b[1] == 0xd8) {
		long at = 2;
		uint8 s[9];
		for (int i = 0; i < 200; i++) {
			f.seek(at, FileSeek.SET);
			if (f.read(s) < 4 || s[0] != 0xff) break;
			uint8 m = s[1];
			if (m >= 0xc0 && m <= 0xcf && m != 0xc4 && m != 0xc8 && m != 0xcc) {
				h = s[5] << 8 | s[6];
				w = s[7] << 8 | s[8];
				break;
			}
			at += 2 + (s[2] << 8 | s[3]);
		}
	}
	return w > 0 && h > 0;
}
