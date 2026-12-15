# Following a long command: sources

Part of the agent-ui skill: read [SKILL.md](../SKILL.md) first.

Your tool calls run one after another: while you wait on a command, nothing you'd update moves. Give the component a
**`source`** instead, and Emacs updates it from what happens, while you go on:

- `{"command": "make -j8"}`: Emacs runs it (in your directory, or `dir`); the reply names a `log` with all its output,
  for you to read later. When it ends: `done` (exit 0) or `failed` (else), patches where `$code` is the exit code; a
  progress bar is marked done or failed by itself.
- `{"file": "build.log", "from": "end"}`: a file followed as it grows (yours: `make > build.log 2>&1 &`).
- `{"poll": "df -h /", "every": 10}`: a command run every so many seconds.

Emacs isn't in your sandbox, so a `command`, a `poll` or a `file` outside your project **waits for the user's yes**:
it's shown with Allow and Deny under it, and your reply's `source` says `"waiting": true`. Say what it's for, in a
line, and go on: it starts once they allow it (the same command again then runs unasked in that canvas). Denied, its
`error` says so. A file in your project (your session's) is read unasked; with no session, or one in the user's
home folder, every file waits.

Each line of its output that matches a rule's `match` changes the component: `set` as an update, `append` as an
append. In them, a string that's only `"$1"` is that group (a number if it reads as one), `"$0"` the match, and `$N`
in other text is replaced. `match` is a regular expression as in `grep -E` (groups, `\d`, `\s`, `\w`, `|`, `?`, `+`,
`*`, `{n,m}`), written in JSON: each `\` doubled (`\\d`, `\\[`). Never repeat a group of repeats (`(\w+\s?)*`: refused,
it can freeze Emacs); repeat a class instead (`[\w\s]*`). `tail: N` instead sets a `text` component to the last N
lines; `into: PROP` sets that property to all of it (a `diff`'s `diff`).

```sh
agent-ui show <<'EOF'
{"id": "build", "type": "progress", "title": "Build", "max": 1,
 "source": {"command": "ninja -C build",
            "match": "^\\[(\\d+)/(\\d+)\\] (.*)$",
            "set": {"value": "$1", "max": "$2", "label": "$3"}}}
EOF
agent-ui show <<'EOF'
{"id": "tests", "type": "table", "title": "Tests", "columns": ["Test", "Result"], "key": "Test",
 "source": {"command": "cargo test 2>&1",
            "rules": [{"match": "^test (\\S+) \\.\\.\\. (ok|FAILED|ignored)$",
                       "append": {"rows": [["$1", "$2"]]}}],
            "failed": {"title": "Tests: failed (exit $code)"}}}
EOF
agent-ui show <<'EOF'
{"id": "log", "type": "text", "title": "Server log", "text": "",
 "source": {"file": "server.log", "from": "end", "tail": 8}}
EOF
agent-ui show <<'EOF'
{"id": "mem", "type": "chart", "title": "Memory", "unit": "MB", "window": 60, "values": [],
 "source": {"poll": "ps -o rss= -p 4242", "every": 5,
            "match": "(\\d+)", "append": {"values": ["$1"]}}}
EOF
```

`agent-ui list` says how each source goes: `running`, `paused` (a poll or file waits while its canvas is in no window,
and catches up once it's shown), `exit`, `lines` read, its `log`, and the `error` of a change its
rules made that the component refused (a value that isn't a number...), or why it couldn't run (its `dir` missing: the
component is shown without it, the `show` reply's `source` says so). A source stops when its component is removed or
shown again, or the session's canvas closes: a command still running is killed, its log deleted; one that ended
keeps its log (a progress bar that closed itself too) until the canvas closes. To show progress from a script of your own, update the component from it
(`agent-ui update ...` in its loop; `batch` for many at once).
