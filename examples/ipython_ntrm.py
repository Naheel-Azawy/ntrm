# Matplotlib figures in IPython, drawn by ntrm below the prompt.
#
#   ipython -i ipython_ntrm.py
#
# or copy this file to ~/.ipython/profile_default/startup/ to have it always.
# Outside an ntrm terminal each figure opens in a window, and IPython waits
# until it is closed.
import atexit, itertools, os, shutil, subprocess, tempfile

import matplotlib
matplotlib.use("Agg")                  # draw to files, no toolkit window
import matplotlib.pyplot as plt
from IPython import get_ipython

_dir = tempfile.mkdtemp(prefix="ntrm-plot-")          # private to this user
atexit.register(shutil.rmtree, _dir, ignore_errors=True)
_count = itertools.count(1)


def show(*args, **kwargs):
    """Show every open figure, then close it."""
    for number in plt.get_fignums():
        path = os.path.join(_dir, f"{next(_count)}.png")
        plt.figure(number).savefig(path)
        plt.close(number)
        subprocess.run(["ntrm", "show", path], check=False)


plt.show = show
# as in notebooks: figures appear after the cell that made them
get_ipython().events.register("post_execute", show)
