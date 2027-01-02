# ntrm: `ntrm' is the small front end (GLib only), `ntrm-ui' the windows and
# terminals. make [WEB=0] [GPU=1] [LAYER_SHELL=0] [DEBUG=1] [ASAN=1]

PREFIX  ?= /usr/local
# where Emacs looks for libraries installed for everyone
ELISPDIR ?= $(PREFIX)/share/emacs/site-lisp
VALAC   ?= valac
BUILD    = build
# to run a program of $(BUILD), which may be an absolute path
HERE     = $(if $(filter /%,$(BUILD)),,./)
# the web view is built by default; WEB=0 leaves it (and webkitgtk) out
WEB     ?= 1
HAVE_WEB = $(filter-out 0,$(WEB))

ifdef DEBUG
FLAGS    = -g -X -O0 -X -g
else
FLAGS    = -X -Os -X -fno-asynchronous-unwind-tables -X -ffunction-sections \
           -X -fdata-sections -X -Wl,--gc-sections -X -Wl,--as-needed -X -s \
           -X -DG_DISABLE_CAST_CHECKS \
           -X -U_FORTIFY_SOURCE -X -D_FORTIFY_SOURCE=3
endif
ifdef ASAN
FLAGS    = -g -X -O1 -X -g -X -fsanitize=address -X -fsanitize=undefined -X -fno-omit-frame-pointer
endif
# valac's C trips these two checks (GLib's g_once macros, untyped arrays). No
# other C warning is hidden. Without VALA_STRICT_C newer valac turns the first
# one back on from inside the file, over the command line.
# asked for here and not left to the distribution's compiler defaults
HARDEN   = -X -fstack-protector-strong -X -fstack-clash-protection \
           -X -Wl,-z,relro -X -Wl,-z,now -X -Wl,-z,noexecstack
PIE      = -X -fPIE -X -pie
COMMON   = $(FLAGS) $(HARDEN) -X -DVALA_STRICT_C -X -Wno-incompatible-pointer-types -X -Wno-discarded-qualifiers --pkg posix

# the project may sit in a directory with any name (spaces, brackets): never
# hand a full path to make's functions or to the shell unquoted
# every output and intermediate stays in $(BUILD): valac writes its C files
# under -d, one directory per target so that `make -j' is safe
VALA     = $(VALAC) $(COMMON) -b . -d $(BUILD)/obj/$(@F) -o "$(if $(filter /%,$@),$@,$$PWD/$@)"

CORE     = $(wildcard src/core/*.vala) src/core/sys.c $(BUILD)/data.vala
UI       = $(wildcard src/ui/*.vala) src/ui/xc.c src/ui/compat.c src/ui/arabic.c src/ui/png.c src/main.vala
UIPKG    = --pkg linux --pkg gtk4 --pkg gtk4-x11 --pkg x11 --pkg gee-0.8 \
           --pkg vte-2.91-gtk4 --pkg gmodule-2.0 --pkg gio-unix-2.0 -X -lm -X -lX11 \
           $(shell pkg-config --cflags --libs pangofc pangocairo fontconfig libpng | sed 's/[^ ][^ ]*/-X &/g')

# windows are drawn by the CPU, which takes less memory; GPU=1 leaves it to GTK
GPU     ?= 0
ifneq ($(filter-out 0,$(GPU)),)
UIPKG   += -D GPU
endif

# Wayland placement and docking: built in when gtk4-layer-shell is installed
LAYER_SHELL ?= $(shell pkg-config --exists gtk4-layer-shell-0 && echo 1)
ifneq ($(filter-out 0,$(LAYER_SHELL)),)
UIPKG   += -D LAYER_SHELL $(shell pkg-config --cflags --libs gtk4-layer-shell-0 | sed 's/[^ ][^ ]*/-X &/g')
UI      += src/wayland/layer.vala
endif

# Window listing on Wayland: needs wayland-scanner (make WAYLAND=0 leaves it out)
WAYLAND ?= $(shell pkg-config --exists wayland-client wayland-scanner gtk4-wayland && echo 1)
TOPLEVEL = src/wayland/wlr-foreign-toplevel-management-unstable-v1.xml
SCANNER  = $(shell pkg-config --variable=wayland_scanner wayland-scanner)
ifneq ($(filter-out 0,$(WAYLAND)),)
UIPKG   += -D WAYLAND $(shell pkg-config --libs wayland-client | sed 's/[^ ][^ ]*/-X &/g') \
           -X "-I$(BUILD)" src/wayland/toplevel.c $(BUILD)/toplevel-protocol.c
UI      += src/wayland/toplevel.vala
WLGEN    = $(BUILD)/toplevel-protocol.c $(BUILD)/toplevel-protocol.h
endif

all: $(BUILD)/ntrm $(BUILD)/ntrm-ui $(if $(HAVE_WEB),$(BUILD)/ntrm-web.so)

# rebuild when the options change: a stamp that is rewritten only then
STAMP := $(VALAC) $(COMMON) $(UIPKG)
$(BUILD)/flags: FORCE
	@mkdir -p $(BUILD)
	@echo '$(STAMP)' | cmp -s - $@ || echo '$(STAMP)' > $@
FORCE:

$(BUILD)/data.vala: src/style.css src/shell/ntrm-lib.sh
	@mkdir -p $(BUILD)
	@{ printf 'public const string CSS = """'; cat src/style.css; printf '""";\n'; \
	   printf 'public const string SHELL_LIB = """'; cat src/shell/ntrm-lib.sh; printf '""";\n'; } > $@

$(BUILD)/ntrm: $(CORE) $(wildcard src/client/*.vala) $(BUILD)/flags
	$(VALA) $(PIE) --pkg linux -X -lm $(CORE) $(wildcard src/client/*.vala)

$(BUILD)/toplevel-protocol.h: $(TOPLEVEL)
	@mkdir -p $(BUILD)
	$(SCANNER) client-header $< $@
$(BUILD)/toplevel-protocol.c: $(TOPLEVEL)
	@mkdir -p $(BUILD)
	$(SCANNER) private-code $< $@

$(BUILD)/ntrm-ui: $(CORE) $(UI) $(BUILD)/flags $(WLGEN) $(if $(WLGEN),src/wayland/toplevel.c)
	$(VALA) $(PIE) $(UIPKG) $(CORE) $(UI)

$(BUILD)/ntrm-web.so: src/web/web.vala $(BUILD)/flags
	@pkg-config --exists webkitgtk-6.0 || { echo "webkitgtk-6.0 is not installed: install it, or make WEB=0"; exit 1; }
	$(VALA) --pkg gtk4 --pkg webkitgtk-6.0 --library ntrm-web \
		-X -fPIC -X -shared src/web/web.vala

$(BUILD)/unit: $(wildcard src/core/*.vala) src/core/sys.c tests/unit.vala $(BUILD)/flags
	$(VALA) src/core/*.vala src/core/sys.c tests/unit.vala

unit: $(BUILD)/unit
	$(HERE)$(BUILD)/unit

# needs clang (libFuzzer)
$(BUILD)/fuzz: $(wildcard src/core/*.vala) src/client/imagesize.vala src/core/sys.c tests/fuzz.vala
	@rm -rf $(BUILD)/fz && mkdir -p $(BUILD)/fz
	$(VALAC) -C --pkg posix --library fz -b . -d $(BUILD)/fz src/core/*.vala src/client/imagesize.vala tests/fuzz.vala
	clang -g -O1 -DVALA_STRICT_C -Wno-incompatible-pointer-types -Wno-incompatible-pointer-types-discards-qualifiers -Wno-unused-value -Wno-duplicate-decl-specifier -D_GNU_SOURCE= -include stddef.h -include stdlib.h -include string.h -fsanitize=fuzzer,address,undefined -o $@ $$(find $(BUILD)/fz -name '*.c') \
		src/core/sys.c $$(pkg-config --cflags --libs glib-2.0 gobject-2.0)

fuzz: $(BUILD)/fuzz
	@mkdir -p $(BUILD)/corpus
	ASAN_OPTIONS=detect_leaks=0 $(HERE)$(BUILD)/fuzz -artifact_prefix=$(BUILD)/ -max_len=4096 -max_total_time=$(or $(FUZZ_TIME),30) $(BUILD)/corpus tests/corpus

check: all unit
	NTRM_BUILD="$(BUILD)" sh tests/run.sh

check-wayland: all unit
	NTRM_TEST_WAYLAND=1 NTRM_BUILD="$(BUILD)" sh tests/run.sh

install: all
	install -Dm755 "$(BUILD)/ntrm" "$(DESTDIR)$(PREFIX)/bin/ntrm"
	install -Dm755 "$(BUILD)/ntrm-ui" "$(DESTDIR)$(PREFIX)/lib/ntrm/ntrm-ui"
	install -Dm644 docs/ntrm.1 "$(DESTDIR)$(PREFIX)/share/man/man1/ntrm.1"
	install -Dm644 extras/plugins/emacs/ntrm-mode.el "$(DESTDIR)$(ELISPDIR)/ntrm-mode.el"
	for f in data/icons/*.svg; do install -Dm644 "$$f" "$(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/actions/$${f##*/}"; done
	if [ -n "$(HAVE_WEB)" ] && [ -f "$(BUILD)/ntrm-web.so" ]; then install -Dm755 "$(BUILD)/ntrm-web.so" "$(DESTDIR)$(PREFIX)/lib/ntrm/ntrm-web.so"; fi

clean:
	rm -rf "$(BUILD)"
	rm -f ntrm ntrm-ui ntrm-web.so ntrm-web.vapi   # left by older Makefiles

.PHONY: all unit check check-wayland install clean
