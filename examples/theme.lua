#!/usr/bin/env -S ntrm exec lua
print(":: set prompt=Theme")
print("light") print("dark")
io.stdout:flush()
if io.read("l"):match("^(%S+)") == "accept" then
    os.execute("theme-set " .. io.read("l"))
end
