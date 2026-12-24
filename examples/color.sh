#!/usr/bin/env -S ntrm exec sh
#
# Pick a color from a list, then confirm it in a dialog.
#
# ntrm starts this script with two pipes:
#   stdout -> ntrm    every line printed is protocol: "::" lines are commands,
#                     all other lines are items
#   stdin  <- ntrm    every user action arrives as an event
#   stderr            untouched: still goes to the terminal or a log

# --- Step 1: show the list ----------------------------------------------

# A command: set the prompt shown before the search box.
echo ':: set prompt=Color'

# Three plain lines, so three items. No view was declared, so they go to
# an implicit view that appears on the first line.
printf '%s\n' red green blue

# --- Step 2: wait for the choice ----------------------------------------

# Every event starts with one header line:  NAME N key=value...
#   ev    the event name: "accept" (Enter) or "abort" (Esc)
#   n     how many value lines follow the header
#   rest  the remaining keys, e.g. "view=main key=enter query=gr"
read -r ev n rest

# On abort (n is 0, no value lines follow), stop with status 1.
# ntrm exits with the same status.
[ "$ev" = accept ] || exit 1

# One value line follows an accept in a single-choice list: the item.
# Values are never quoted; an item cannot contain a newline.
read -r color

# --- Step 3: ask for confirmation ---------------------------------------

# The list closed when the user accepted. This line starts a fresh view
# that holds only a dialog:
#   paint            the dialog's id, repeated in its answer
#   kind=confirm     two buttons, no text field
#   text="..."       the message; quoted because it contains spaces
#   ok=Paint         the label of the OK button
# $color is safe inside the quotes because it is one of our fixed words.
# For arbitrary text, use nt_quote from "ntrm shell-lib".
echo ":: ask paint kind=confirm text=\"Paint it $color?\" ok=Paint"

# --- Step 4: read the answer --------------------------------------------

# The answer is "answer 0 id=paint button=ok" or "... button=cancel".
# n is 0: a confirmation returns no text (an input dialog would send one line).
read -r ev n rest

# Match the whole key, so text inside another key cannot match by accident.
case " $rest " in
*" button=ok "*)
    # stderr, not stdout: a line on stdout would become a new item.
    echo "painting $color" >&2
    ;;
esac

# The script ends here, and ntrm closes with it.
