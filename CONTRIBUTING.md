# Contributing to Agent UI

## Before contributing

When submitting a PR, please keep the checkboxes from the [PR template](.github/PULL_REQUEST_TEMPLATE.md) and check
them off as applicable.

Before implementing a new feature, please **file a [feature request](https://github.com/smyrgeorge/agent-ui/issues/new/choose)
first** to discuss the proposal: the problem, the JSON you have in mind, and whether it changes what agents send or get
back. This helps ensure alignment with the project's direction and prevents unnecessary work.

As the maintainer, I must be mindful of every feature I accept, since I inherit the code to maintain it. Some features
are better suited outside the package: a component type of your own (`agent-ui-define`, see
[Custom types](docs/custom-types.md)), or a package of its own built on Agent UI's [Lisp interface](docs/lisp.md).
I'll gladly link to it.

Found a bug? `M-x agent-ui-report-bug` (or `b` on a component in a canvas) writes the report for you, with the
component's JSON, its drawing and your environment.

## Getting set up

You need Emacs 29.1 or later and git. `make melpazoid` also needs Docker and python3.

```sh
make deps      # clone the dependencies into .deps/ (agent-shell, acp, shell-maker, vui, ...)
make compile   # byte-compile everything, the tests too, warnings as errors
make lint      # package-lint and checkdoc
make test      # the unit tests, in emacs -Q --batch
make melpazoid # the checks MELPA's reviewers run (Docker)
```

To use your own checkouts of the dependencies instead of `.deps/`, override `DEPS`, for example
`make test DEPS="../agent-shell ../acp.el ../shell-maker ../vui.el"`.

## Style (or personal preference TBH)

There are lots of ways to accomplish things in Emacs Lisp. Some of the following are merely preferences, but as the
maintainer, it really simplifies things for me when the code base does each thing one way.

### Components are plists

A component is a plist, as `json-parse-string` makes it from the agent's JSON (`:object-type 'plist :array-type
'list`). So are a type's checked properties (`props`) and the context it's drawn in (`ctx`). Please stick with plists
and `plist-get` for Agent UI's own data, rather than converting to alists or hash tables. Hash tables are for
registries and caches looked up by key.

```elisp
'(:type "progress" :id "build" :title "Build" :value 3 :max 12)

(plist-get component :max)
```

agent-shell's own state is alists: read it where Agent UI meets agent-shell, with `map-elt` and `map-nested-elt` as
agent-shell does.

### Use `:kebab-case` keywords, camelCase only for protocol data

A component's properties are kebab-case in JSON (`"mark-face"`, `"row-actions"`), so they're `:kebab-case` keywords in
Lisp. Name new properties and internal keys the same way. Reserve camelCase for protocol data (MCP's `:inputSchema`,
`:protocolVersion`) and SVG attributes (`viewBox`), so it's easy to tell what belongs to a protocol and what's ours.

### cl-lib, seq.el and subr-x, and no new dependencies

The code base uses `cl-lib` (`cl-loop`, `cl-incf`, `cl-flet`, `cl-defun`), `seq.el` and `subr-x`. Use `cl-defun` with
`&key` for optional, named arguments, as `agent-ui-show` takes `:canvas` and `:section`.

Please don't add a dependency. `Package-Requires` is Emacs 29.1, agent-shell and vui, and every user installs what's
listed there. If you think one is worth it, say so in an issue first.

### Flatten `when`/`if`/`let` blocks

Overall, try to flatten things. Look out for unnecessarily nested blocks and flatten them if possible. LLMs are
especially generous with nesting. For example, prefer `when-let*` over nested `let` + `when` to reduce indentation and
improve readability.

```elisp
;; Avoid
(let ((buffer (get-buffer name)))
  (when buffer
    (with-current-buffer buffer
      (agent-ui--flush))))

;; Prefer (flatten let + when into when-let*)
(when-let* ((buffer (get-buffer name)))
  (with-current-buffer buffer
    (agent-ui--flush)))
```

Similarly, flatten `when-let*` + a nested `when` or `unless` by using boolean guard clauses as bindings in `when-let*`.

```elisp
;; Avoid
(when-let* ((title (plist-get props :title)))
  (unless (string-empty-p title)
    (insert (propertize title 'face 'agent-ui-title))))

;; Prefer (use a boolean binding as a guard clause)
(when-let* ((title (plist-get props :title))
            ((not (string-empty-p title))))
  (insert (propertize title 'face 'agent-ui-title)))
```

### Prefer `let` over `let*`

Only use `let*` when bindings depend on each other. LLMs tend to default to `let*` even when there are no dependencies
between bindings.

For conditional bindings, use `when-let*` and `if-let*`. The non-star `when-let` and `if-let` are obsolete as of
Emacs 31.1, and CI byte-compiles on 31.1 with warnings as errors.

### Avoid unnecessary `let`/local variables

Prefer inlining single-use expressions rather than binding them in a `let`, unless the binding significantly improves
readability. LLMs tend to introduce local variables for something like `plist-get` (the equivalent of saving
`foo.someField` to a local variable in other languages).

```elisp
;; Avoid
(let ((text (plist-get props :text))
      (width (plist-get ctx :width)))
  (agent-ui-wrap text width))

;; Prefer
(agent-ui-wrap (plist-get props :text) (plist-get ctx :width))
```

### Prefer `when`/`unless` over single-branch `if`

Use `when` or `unless` instead of `if` when there's only one branch.

```elisp
;; Avoid
(if (not (file-regular-p file))
    (agent-ui--fail "file: %s isn't a regular file" file))

;; Prefer
(unless (file-regular-p file)
  (agent-ui--fail "file: %s isn't a regular file" file))
```

### Errors say what's wrong, for the agent to fix it

Agents read Agent UI's errors and fix their next call from the message alone. Signal them with `agent-ui--fail`
(`agent-ui-error`). Name the type and the property, then say what's wrong and what would be right: `text: text is
required`, or a choice's `must be one of` followed by its values. Use `user-error` for mistakes in the user's own
commands.

Don't silence errors with `ignore-errors`. Check for the failure first, catch only the error you expect with
`condition-case`, or demote it with a message saying what failed (`with-demoted-errors "Agent UI: ...: %S"`).

### Load nothing at Emacs's start

Only `agent-ui.el` loads with Emacs. Its parts (`agent-ui-parts.el`) load the first time agent-shell loads or Agent UI
is used, and each component type loads the first time it's used (the list in `agent-ui-components.el`). Please keep it
that way:

- Require a new file from where it's used, or autoload its entry points.
- Use `declare-function` and `defvar` for what another file defines, instead of requiring it only to silence the
  compiler.
- Don't add hooks or advice when a file loads. `agent-ui-mode` adds them.

### Names

Public names start with `agent-ui-`, internal ones with `agent-ui--`. A type's file uses its own prefix
(`agent-ui-table-`, `agent-ui-table--`). Hook functions end in `-h` and advice in `-a` (`agent-ui--pane-sync-h`,
`agent-ui--system-prompt-a`).

Packages built on Agent UI call its public functions ([docs/lisp.md](docs/lisp.md)). Treat their names and arguments
as an API: don't rename them or change their arguments in passing.

### Every type draws as text, in the theme's colours

Agent UI works in a terminal. Every type has a `:text` drawing; `:gui` adds a richer one for graphical frames
(SVG charts, gauges, images) but never replaces it. Take colours from faces (`agent-ui-success`, `agent-ui-muted`,
`agent-ui-accent`...) so they follow the user's theme, dark or light. Check a new drawing in `emacs -nw` and in a
graphical frame, with a dark theme and a light one.

### The agent's JSON is data, never code

Nothing an agent sends runs as code. A language's mode highlighting a snippet runs with its hooks delayed, and the
external tools (mmdc, MathJax, LaTeX) run outside the agent's project. Code from a repository (a dashboard) or written
by the agent (a type it made) runs only once the user trusts or keeps it (`agent-ui-trust.el`, `agent-ui-staging.el`).
Keep it that way, and look out for new ways in: a file name that's a property, a command's arguments, a format string.

### Keep drawings bounded

Agents can send big components, and the canvas redraws often. Cap what can grow, as `agent-ui-max-chars` caps a
drawing and a heatmap caps its rows. For a type that's appended to, such as a log, give it an `:extend` so only what's
new is drawn.

### Move substantial functionality to separate files

The code is split by concern (`agent-ui-canvas.el`, `agent-ui-pane.el`, `agent-ui-request.el`...) and by type
(`agent-ui-TYPE.el`). `agent-ui-core.el` and `agent-ui-canvas.el` are already large: when adding substantial new
functionality, put it in a file of its own.

### Avoid premature customization

Don't add a `defcustom` for a new feature right away. Start with opinionated defaults and let the feature settle before
opening it up for customization. Every `defcustom` becomes public API to maintain. When one is warranted, add it to
[docs/customization.md](docs/customization.md), which lists every option.

### Docstrings: checkdoc-clean, with examples

`make checkdoc` must pass on Emacs 29 and 30, whose checkdoc wants docstring lines within 80 columns and a first line
that's a complete sentence. They measure a line as it is in the file, an escaped quote (`\"`) counting 2. Emacs 31's
checkdoc doesn't measure lines, so `make checkdoc` measures them there as 29 and 30 do.

Include concrete examples in docstrings, so readers can understand a function without reading its implementation.
This is especially useful for inputs that are converted into some output: a component as a plist,
`(:value 3 :max 12)`, says more than a description of one.

A type's docstring and its properties' descriptions in `agent-ui-define` are what `agent-ui types TYPE` gives the
agent: write them for an agent choosing and filling in the type. They're kept in `agent-ui-catalog.el` too, so that
the catalog is given without loading every type's file (each session's MCP server asks for it as it starts): run
`make catalog` after changing them. A test fails until you do.

### Comments say why; no LLM-generated comments or emojis

A comment says why the code is the way it is, not what the next line does. Remove comments obviously written by an
LLM (such as ones referencing "previous code" or restating the obvious). Avoid emojis in code and output strings; the
canvas's own glyphs (✓, ⚠) are deliberate.

### File headers

A new file starts with the same header as the others: its name and summary with `lexical-binding: t`, the copyright,
`Author:`, `Assisted-by: TOOL:MODEL` when an AI tool helped write it, `URL:`, the GPL notice, a `Commentary:` saying
what the file is for, and the closing `provide` and `;;; FILE.el ends here`.

### Code/feature consistency

Please look for a similar feature in the code base and follow its pattern where possible. A new type, for example, is
best started from an existing type of the same kind.

### Keep PRs small and focused

Prefer smaller PRs whenever possible. They're easier to review and less likely to introduce issues. If a change can be
split into independent steps, submit them as separate PRs.

Don't include unrelated changes (whitespace, indentation, formatting) in your PR. If you'd like to do a cleanup, please
submit it as a separate PR.

Commit subjects name the area, then say what's true after the change, in one line, such as
`Graph: an edge ends at its arrowhead's base`. Add the issue's number when there is one: `(#42)`.

## Code checks

Before submitting a PR, please run:

```sh
make compile   # byte-compile warnings are errors, for the package and its tests
make lint      # package-lint and checkdoc
make test
```

CI runs the same on Emacs 29.1, 30.2, 31.1 and a snapshot, plus melpazoid. Code must work on Emacs 29.1, the oldest
version supported: use nothing newer without a fallback.

## Personally review your own code

If you're using LLM-assisted tools to write code, personally review the code yourself before submitting a PR. Make sure
you understand the code and are in a position to explain what it does and how it does it, and that you will personally
vouch for its quality.

## Tests

Every change comes with tests: a new feature, tests for it; a fix, a test that fails without it.

Tests live under the `tests` directory, one file for each source file (`tests/agent-ui-FILE-tests.el`), named
`agent-ui-FILE/what-it-checks` (a type's are `agent-ui-components/TYPE`):

```sh
ls tests/*-tests.el
```

`tests/agent-ui-test-helper.el` is loaded first and gives each run a temp folder of its own. A type's tests use
`tests/agent-ui-components-test-helper.el` to draw a component as text and in a graphical frame, read the face at a
word, and get the error a wrong component gets.

## Running tests

```sh
make test   # every test, in emacs -Q --batch
make test TEST_FILES="tests/agent-ui-test-helper.el tests/agent-ui-table-tests.el"   # one file's
```

`make test` runs `scripts/test.sh`, which keeps the tests out of reach of your Emacs server. Their Emacs gets an
`XDG_RUNTIME_DIR` and a `TMPDIR` of its own (where Emacs puts its server's socket and `emacsclient` looks for it), and
no `EMACS_SOCKET_NAME`. A test that starts a server binds `server-socket-dir` to a temp folder of its own too. If your
socket (`server`, in `$TMPDIR/emacsUID/` or `$XDG_RUNTIME_DIR/emacs/`) was deleted or made anew during the run, the run
fails and says so: `M-x server-start` makes it again.

Run the tests in batch, not in your own Emacs: the test helper points `user-emacs-directory` and
`temporary-file-directory` at a temp folder and advises image functions and `server-start`, which you don't want in
your session.

### On a Mac, in Docker

On a Mac with Docker running, `make test` runs the tests in a Linux container (`scripts/test-docker.sh`), where programs
start faster. The output, the exit status and the variables are the same: `TEST_FILES` and `DEPS`.

- **Without Docker** (not installed, or not running), they run on the Mac, and a line says so. The same with an
  `EMACS` of your own.
- **On the Mac on purpose:** `TESTS_ON=local make test`. A change that touches what differs there (processes, files,
  sockets, the display) needs it: CI runs the tests on Ubuntu only, so nothing else runs them on macOS.
- **A test that fails in Docker is a failure.** It isn't run again on the Mac.
- **Its image** has Emacs 31.1 (`scripts/test.Dockerfile`). It's built the first time, in two minutes or so, and again
  when that file changes. `TESTS_IMAGE` names another; one named `doom-config-tests`, the maintainer's, is used when
  it's there.
- **The tests get a copy of your checkout.** What they write there is gone with the container. A failed run's logs are
  on the Mac, at the path it prints, when it prints one.

On Linux, `make test` runs them directly.

## Documentation

The user's documentation is in [docs/](docs/) and the [README](README.md). What agents read is the skill in
[skills/agent-ui/](skills/agent-ui/) (`SKILL.md` and its references) and the system prompt
(`agent-ui-agent-context`). A change to what agents send or get back (a type, a property, an operation, a reply)
updates both. The tests check the skill:

- every type has a `` ### `TYPE` `` section, in `SKILL.md` or a reference, and is named in `SKILL.md`'s catalog;
- every operation is named in `SKILL.md`;
- each `agent-ui show`, `update` and `append` example in it runs;
- `SKILL.md` stays under 12 KB: every agent reads all of it, so what's needed only at times goes into a reference.

The README's screenshots and GIFs are made by `make media` (macOS; see `scripts/media.sh`). Don't edit them by hand.

## Adding a component type

1. `agent-ui-TYPE.el`: the type, with `agent-ui-define` (`:props`, `:example`, `:text`, and `:gui` if it draws
   differently in a graphical frame).
2. `agent-ui-components.el`: the type added to the list, so it loads the first time it's used.
3. `tests/agent-ui-TYPE-tests.el`: it drawn as text and in a graphical frame, its errors, its example.
4. `docs/components.md`: its section, with a JSON example. `README.md`: the type in its Components list. The number
   of types, wherever it's given (`README.md`, `docs/README.md`, `docs/components.md`, `docs/custom-types.md`).
5. `skills/agent-ui/`: the type in `SKILL.md`'s catalog, and its section in `SKILL.md` or the reference it belongs to.
6. `agent-ui-agent-context` (`agent-ui-agent.el`), if agents should know from their system prompt when to reach for it.
