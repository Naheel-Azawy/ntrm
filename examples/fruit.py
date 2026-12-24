#!/usr/bin/env -S ntrm exec python3
import sys

def send(*lines):
    print(*lines, sep="\n", flush=True)

def event():
    head = sys.stdin.readline().split()       # quoted header values are not split correctly here;
    n = int(head[1])                          # a real client parses them with the rules of 5.1
    return head[0], head[2:], [sys.stdin.readline().rstrip("\n") for _ in range(n)]

send(":: set prompt=Fruit multi",
     ":: items <<X7q", "apple", "banana", "cherry", "X7q")
name, keys, values = event()
if name == "accept":
    send(f':: note "{len(values)} chosen"')
