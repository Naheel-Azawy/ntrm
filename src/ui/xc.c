/* the few Xlib calls the vapi does not have */
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <string.h>

void nt_x_hints(Display *d, Window w, int x, int y, int width, int height, int place) {
	XSizeHints h;
	memset(&h, 0, sizeof h);
	h.flags = PMinSize | PMaxSize | (place ? PPosition | USPosition : 0);
	h.x = x;
	h.y = y;
	h.min_width = h.max_width = width;
	h.min_height = h.max_height = height;
	XSetWMNormalHints(d, w, &h);
}

/* the properties of the root window too, on top of what is selected already */
void nt_x_root_properties(Display *d) {
	XWindowAttributes a;
	if (XGetWindowAttributes(d, DefaultRootWindow(d), &a))
		XSelectInput(d, DefaultRootWindow(d), a.your_event_mask | PropertyChangeMask);
}

void nt_x_screen(Display *d, int *w, int *h) {
	*w = DisplayWidth(d, DefaultScreen(d));
	*h = DisplayHeight(d, DefaultScreen(d));
}

void nt_x_activate(Display *d, Window w) {
	XEvent e;
	memset(&e, 0, sizeof e);
	e.xclient.type = ClientMessage;
	e.xclient.window = w;
	e.xclient.message_type = XInternAtom(d, "_NET_ACTIVE_WINDOW", False);
	e.xclient.format = 32;
	e.xclient.data.l[0] = 2;	/* from a pager */
	XSendEvent(d, DefaultRootWindow(d), False, SubstructureRedirectMask | SubstructureNotifyMask, &e);
	XFlush(d);
}

/* whether the keyboard focus is in some other window than w: a grab or a
   drag takes the focus events but leaves the focus where it was */
int nt_x_focus_left(Display *d, Window w) {
	Window at = None, root, parent, *kids;
	unsigned int n;
	int revert;
	XGetInputFocus(d, &at, &revert);
	while (at != None && at != PointerRoot) {
		if (at == w) return 0;
		kids = NULL;
		if (!XQueryTree(d, at, &root, &parent, &kids, &n)) break;
		if (kids) XFree(kids);
		if (at == root) break;
		at = parent;
	}
	return 1;
}

/* the rectangle w takes on the screen: its top-level frame and border */
void nt_x_outer(Display *d, Window w, int *x, int *y, int *width, int *height) {
	Window root = None, parent, *kids, r;
	unsigned int n, wd, ht, bw, depth;
	*x = *y = *width = *height = 0;
	for (;;) {
		kids = NULL;
		if (!XQueryTree(d, w, &root, &parent, &kids, &n)) return;
		if (kids) XFree(kids);
		if (parent == root || parent == None) break;
		w = parent;
	}
	if (!XGetGeometry(d, w, &r, x, y, &wd, &ht, &bw, &depth)) return;
	*width = wd + 2 * bw;
	*height = ht + 2 * bw;
}

/* asks the manager of a mapped window to add a state to it */
void nt_x_add_state(Display *d, Window w, const char *state) {
	XEvent e;
	memset(&e, 0, sizeof e);
	e.xclient.type = ClientMessage;
	e.xclient.window = w;
	e.xclient.message_type = XInternAtom(d, "_NET_WM_STATE", False);
	e.xclient.format = 32;
	e.xclient.data.l[0] = 1;	/* add */
	e.xclient.data.l[1] = (long) XInternAtom(d, state, False);
	e.xclient.data.l[3] = 1;	/* from an application */
	XSendEvent(d, DefaultRootWindow(d), False, SubstructureRedirectMask | SubstructureNotifyMask, &e);
}
