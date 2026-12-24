/* Arabic in the terminal.
 *
 * VTE on GTK 4 draws only the first piece of a cell whose letter and marks
 * come from different fonts (FontInfo::get_unistr_info, up to 0.85 at least):
 * the letter disappears and its mark stays. That is common, as many fonts have
 * the marks but not the joined letter shapes (U+FE70 on). So terminals that
 * show marks get a font map of their own, in which only fonts that have both
 * offer Arabic; the others keep only what those lack. Nothing else in the
 * process sees it. */
#include <gtk/gtk.h>
#include <pango/pangocairo.h>
#include <pango/pangofc-fontmap.h>
#include <fontconfig/fontconfig.h>

static const FcChar32 BLOCKS[][2] = {
	{ 0x0600, 0x06ff }, { 0x0750, 0x077f }, { 0x08a0, 0x08ff }, { 0xfb50, 0xfdff }, { 0xfe70, 0xfefc },
};

/* more for each mark a font can put on its letters, and for a fixed width
 * between equals; 0 without the letter shapes */
static int score(FcPattern *p) {
	FcCharSet *cs;
	int n = 0, spacing = FC_PROPORTIONAL;
	if (FcPatternGetCharSet(p, FC_CHARSET, 0, &cs) != FcResultMatch) return 0;
	/* final noon, medial yeh, initial seen, isolated reh */
	if (!FcCharSetHasChar(cs, 0xfee6) || !FcCharSetHasChar(cs, 0xfef4) ||
	    !FcCharSetHasChar(cs, 0xfeb3) || !FcCharSetHasChar(cs, 0xfead)) return 0;
	for (FcChar32 c = 0x064b; c <= 0x0655; c++) n += FcCharSetHasChar(cs, c) ? 1 : 0;
	n += FcCharSetHasChar(cs, 0x0670) ? 1 : 0;
	for (FcChar32 c = 0x06d6; c <= 0x06ed; c++) n += FcCharSetHasChar(cs, c) ? 1 : 0;
	FcPatternGetInteger(p, FC_SPACING, 0, &spacing);
	return n * 2 + (spacing >= FC_DUAL ? 1 : 0);
}

/* named in the `font' setting: the user's choice comes before coverage, if it
 * has the common marks, fathatan to sukun and the small alef */
static gboolean named(FcPattern *p, char **families) {
	FcCharSet *cs;
	if (FcPatternGetCharSet(p, FC_CHARSET, 0, &cs) != FcResultMatch) return FALSE;
	for (FcChar32 c = 0x064b; c <= 0x0652; c++) if (!FcCharSetHasChar(cs, c)) return FALSE;
	if (!FcCharSetHasChar(cs, 0x0670)) return FALSE;
	FcChar8 *f;
	for (int i = 0; FcPatternGetString(p, FC_FAMILY, i, &f) == FcResultMatch; i++)
		for (char **w = families; w != NULL && *w != NULL; w++)
			if (FcStrCmpIgnoreCase(f, (const FcChar8 *) g_strstrip(*w)) == 0) return TRUE;
	return FALSE;
}

static gboolean chosen(FcPattern *p, int best, int best_named, char **families) {
	int n = score(p);
	return best_named > 0 ? n == best_named && named(p, families) : n == best;
}

static PangoFontMap *make_map(const char *font) {
	PangoFontDescription *d = pango_font_description_from_string(font);
	const char *fam = pango_font_description_get_family(d);
	char **families = fam != NULL ? g_strsplit(fam, ",", -1) : NULL;
	PangoFontMap *map = NULL;
	FcConfig *conf = FcInitLoadConfigAndFonts();
	FcFontSet *sets[2] = { NULL, NULL };
	int best = 0, best_named = 0;
	if (conf != NULL) {
		sets[0] = FcConfigGetFonts(conf, FcSetSystem);
		sets[1] = FcConfigGetFonts(conf, FcSetApplication);
	}
	for (int s = 0; s < 2; s++)
		for (int i = 0; sets[s] != NULL && i < sets[s]->nfont; i++) {
			int n = score(sets[s]->fonts[i]);
			best = MAX(best, n);
			if (n > best_named && named(sets[s]->fonts[i], families)) best_named = n;
		}
	if (best > 0) {
		/* the Arabic that the chosen fonts have */
		FcCharSet *arabic = FcCharSetCreate();
		for (int s = 0; s < 2; s++)
			for (int i = 0; sets[s] != NULL && i < sets[s]->nfont; i++) {
				FcPattern *p = sets[s]->fonts[i];
				FcCharSet *cs;
				if (!chosen(p, best, best_named, families) ||
				    FcPatternGetCharSet(p, FC_CHARSET, 0, &cs) != FcResultMatch) continue;
				for (guint b = 0; b < G_N_ELEMENTS(BLOCKS); b++)
					for (FcChar32 c = BLOCKS[b][0]; c <= BLOCKS[b][1]; c++)
						if (FcCharSetHasChar(cs, c)) FcCharSetAddChar(arabic, c);
			}
		for (int s = 0; s < 2; s++)
			for (int i = 0; sets[s] != NULL && i < sets[s]->nfont; i++) {
				FcPattern *p = sets[s]->fonts[i];
				FcCharSet *cs;
				if (chosen(p, best, best_named, families)) continue;
				if (FcPatternGetCharSet(p, FC_CHARSET, 0, &cs) != FcResultMatch ||
				    FcCharSetIntersectCount(cs, arabic) == 0) continue;
				/* fonts from the cache are read-only: replace, not change */
				FcPattern *q = FcPatternDuplicate(p);
				FcCharSet *rest = FcCharSetSubtract(cs, arabic);
				if (q != NULL && rest != NULL) {
					FcPatternDel(q, FC_CHARSET);
					FcPatternAddCharSet(q, FC_CHARSET, rest);
					sets[s]->fonts[i] = q;
					FcPatternDestroy(p);
				} else if (q != NULL) FcPatternDestroy(q);
				if (rest != NULL) FcCharSetDestroy(rest);
			}
		FcCharSetDestroy(arabic);
		map = pango_cairo_font_map_new_for_font_type(CAIRO_FONT_TYPE_FT);
		if (map != NULL) pango_fc_font_map_set_config(PANGO_FC_FONT_MAP(map), conf);
	}
	if (conf != NULL) FcConfigDestroy(conf);   /* the map has its own reference */
	g_strfreev(families);
	pango_font_description_free(d);
	return map;
}

/* the marks and most letters are U+0600 to U+06FF: lead bytes D8 to DB */
gboolean nt_has_arabic(const guint8 *s, int len) {
	for (int i = 0; i < len; i++) if (s[i] >= 0xd8 && s[i] <= 0xdb) return TRUE;
	return FALSE;
}

void nt_arabic_fonts(GtkWidget *w, const char *font) {
	static PangoFontMap *map = NULL;
	static char *made_for = NULL;
	if (made_for == NULL || strcmp(made_for, font) != 0) {
		g_clear_object(&map);
		g_free(made_for);
		made_for = g_strdup(font);
		map = make_map(font);
	}
	gtk_widget_set_font_map(w, map);   /* NULL: the usual one */
}
