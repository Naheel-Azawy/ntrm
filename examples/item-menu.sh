#!/bin/sh
# An item with its own context menu (right click, Menu key or Shift+F10).
# `{}' is the item's value and `{data}' its data, each inside one argument.
exec ntrm script <<'END'
:: menu file <<M
open	Open	run="xdg-open {data}"
copy	Tell the script
-
rm	Delete	confirm="Delete this file" do=remove-item run="rm -- {data}"
M
:: item "notes" menu=file data="/tmp/ntrm-example-notes"
:: set stay=on
END
