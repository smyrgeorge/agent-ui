# Custom types

Each component type is defined once in Lisp, with `agent-ui-define`. You can define your own in your init file, and
the agent can make one when none of the 30 built-in types fits ([below](#types-the-agent-makes)). The functions that
sliders and buttons call, [handlers](#handlers), are defined, and made by the agent, the same way.

## Defining a type

```elisp
;;; dial.el --- Agent UI type dial -*- lexical-binding: t; -*-

(defun agent-ui-dial--text (props ctx)
  "PROPS drawn in CTX's width: [#####.....] 50% LABEL."
  (let* ((value (plist-get props :value))
         (cells (min 20 (max 5 (- (plist-get ctx :width) 30))))
         (full (round (* cells (/ value 100.0)))))
    (concat "[" (propertize (make-string full ?#) 'face 'agent-ui-accent)
            (make-string (- cells full) ?.) "] "
            (format "%d%%" value)
            (if-let* ((label (plist-get props :label))) (concat "  " label) ""))))

(agent-ui-define dial
  "A dial: VALUE percent, with a LABEL."
  :props ((value integer "Percent, 0 to 100" :default 0)
          (label string "What it measures"))
  :example (:value 42 :label "disk")
  :check (lambda (props)
           (unless (<= 0 (plist-get props :value) 100)
             (agent-ui--fail "dial: value must be from 0 to 100"))
           props)
  :text #'agent-ui-dial--text)
```

```sh
agent-ui show '{"id":"disk","type":"dial","value":42,"label":"disk"}'
```

```text
[########............] 42%  disk
```

The type's name is a symbol of `a-z`, `0-9` and `-`. Its documentation string is what the agent reads in the catalog
(`agent-ui types`), so it should say what the type is for. Defining a type again replaces it.

| Keyword | What it is |
|---|---|
| `:props` | Its properties, each `(NAME KIND DOC [:default VALUE] [:required t])`. KIND is `string`, `number`, `integer`, `boolean`, `list`, `any`, `file` (a name relative to the agent's directory; `:default :here` is that directory), or `(choice SYMBOL...)`, whose JSON strings become the symbol. DOC is shown in the catalog. A component is checked against them before it's drawn, and an unknown property is an error listing them. |
| `:example` | A component of the type, as a plist. It's checked when the type is defined and shown in the catalog, where the agent copies it. |
| `:text` | `(lambda (PROPS CTX) ...)`: draws it as text, returning a string, maybe with faces. Required. |
| `:gui` | The same, for a graphical frame: a string, typically with an SVG image on it. Optional; without it, `:text` draws in both. |
| `:animated` | `t`, or `(lambda (PROPS) ...)`: whether it's redrawn as time passes, CTX's `:tick` counting up. A type without it is drawn the same as time passes: in a panel's frames, a child of that type is drawn as last time. The function may return a number instead of `t`: the seconds until its drawing changes, such as a time shown to the second (`agent-ui-format-duration-wait`). It isn't drawn again before then, and the canvas waits till then if nothing else on it moves. |
| `:check` | `(lambda (PROPS) ...)`: checks what a property's kind can't, such as a list's items or properties that go together. It returns PROPS, maybe normalized, or signals `agent-ui-error` (with `agent-ui--fail`). What it returns is drawn; what's kept is the component as given. |
| `:append` | `(lambda (COMPONENT PATCH) ...)`: how `agent-ui append` adds to it, such as a table's rows replaced by key. Without it, each list is appended to. |
| `:prepare` | `(lambda (COMPONENT) ...)`: the component as it's kept, each time it's shown or changed. It's for what the component notes as time passes, such as when a step started. Called again on its own result, it must change nothing. |
| `:extend` | `(lambda (OLD NEW CTX) ...)`: for components that grow, such as a long log. When the component was drawn as OLD and is now NEW, it returns edits that turn OLD's drawing into NEW's, done in order on its lines (from 0): `(replace LINE TEXT)`, `(delete LINE COUNT)`, `(insert BEFORE-END TEXT)`. Or it returns nil, to draw it again. An append then draws only what's appended. A drawing cut at `agent-ui-max-chars` already, or past it once edited, is drawn again whole instead. |
| `:finished` | `(lambda (PROPS) ...)`: `done` when all of it went well, `failed` when some of it didn't, nil while it isn't finished. A type that finishes takes `close` and closes itself once done ([Finished components close](canvas.md#finished-components-close)). |
| `:whole` | `t`: its drawing isn't cut at `agent-ui-max-chars` as a whole; the type keeps its own size in bounds (as a panel does). Otherwise, what it marks with `agent-ui-footer` (its buttons) is kept whole when it's cut. |
| `:framed` | `(lambda (COMPONENT CTX) ...)`: whether the component, as given (not checked), draws its title in its own frame, as a panel with a border does in its top border. Its title is then not drawn over it but given to `:text` and `:gui` as CTX's `:border-title`, to draw cut to fit; its caption stays over it. Without it, the title is over the component. |

`:text` and `:gui` take the component's properties (checked, defaults filled) and a context, `CTX`, a plist:

| Key | What it is |
|---|---|
| `:width` | The width in characters. Fit it. |
| `:graphic` | Non-nil in a graphical frame. |
| `:tick` | Counts up, for animations. |
| `:char-width`, `:line-height` | A character's width and a line's height in pixels, to size an image to the text. |
| `:colors` | How many colours the frame shows, where it's known: a terminal's 8, 16 or 256. Don't tell things apart by colour alone where it's few (a glyph, a word too). |
| `:still` | Non-nil for a still picture (a snapshot): draw no buttons, since they'd do nothing there. |
| `:id` | The component's id, on a canvas. |
| `:border-title` | Its title, for a type whose `:framed` said so: draw it in its frame. Nil otherwise. |

They return the text to insert and don't touch the buffer, so a type can be tested by calling them. Drawing runs in
Emacs's only thread, on each change, so keep it quick. A drawing that signals an error shows the error in the
component's place.

### Loaded when first used

Agent UI's own types aren't loaded with it: each type's file is loaded the first time a component of it is shown,
checked or drawn, so Emacs's start doesn't wait for 30 files. Yours can be too. With the type in `dial.el` on your
`load-path` (ending with `(provide 'dial)`), this in your init file names it in the catalog and loads the file only
when a dial is first used:

```elisp
(agent-ui-autoload-type 'dial 'dial)
```

`agent-ui-load-types` loads every type not loaded yet.

### Helpers

- Text: `agent-ui-pad`, `agent-ui-truncate`, `agent-ui-wrap`, `agent-ui-wrap-hanging` (a list item's rest under its
  text), `agent-ui-format-number`, `agent-ui-format-duration`, `agent-ui-spinner`.
- Time: `(agent-ui-format-duration-wait SECONDS &optional DOWN)` is the seconds until `agent-ui-format-duration` shows
  SECONDS otherwise, counting up or down: what an `:animated` function returns for a time it shows.
- Faces: `agent-ui-accent`, `agent-ui-muted`, `agent-ui-success`, `agent-ui-warning`, `agent-ui-error`, and `bold`.
- Buttons: `(agent-ui-button TEXT ACTION [HELP])` makes text a button that `RET` or a click presses,
  `(agent-ui-button-label LABEL [FACE])` is its text, LABEL after a button's icon (`▶` in a graphical frame whose
  font has it, else `⏵`) and only LABEL underlined (FACE, a colour of its own such as `agent-ui-error`, for both),
  and `(agent-ui-button-row BUTTONS WIDTH)` lays buttons out on lines no wider than WIDTH.
- Badges: `(agent-ui-pill LABEL CTX :face F :filled t :count N)` is a rounded tag, and
  `(agent-ui-pie FRACTION CTX FACE)` shows a fraction as a pie. In a terminal they're text (`[bug 3]`, `◑`); in a
  graphical frame, an SVG of the same width shows over that text, in the theme's colours.
- A type that asks (picks, a note, an answer for the agent) uses the helpers in `agent-ui-ask.el`:
  `agent-ui-ask-pick-button`, `agent-ui-ask-mark`, `agent-ui-ask-all-none`, `agent-ui-ask-note-button`,
  `agent-ui-ask-answer-button`, `agent-ui-ask-answered-line` (the answer once given, locked) and `agent-ui-ask-check`
  (checks a selection). Its state is the component's own `selected`, `note-text` and `answered` properties, saved with
  the session. `choice` is made of them.

## Handlers

A handler is a named function that a [slider](components.md#slider) or a component's
[action](canvas.md#handlers) calls, to control something in Emacs without the agent. Define yours in your init file:

```elisp
(agent-ui-define-handler knot-spin
  "Spin of the 3D knot."
  (lambda (value _component) (my/knot :spin value)))
```

```sh
agent-ui show '{"id":"spin","type":"slider","label":"Spin","min":-5,"max":10,"value":1,"handler":"knot-spin",
                "actions":[{"label":"Reset","handler":"knot-spin","value":0}]}'
```

- Its name is a symbol of `a-z`, `0-9` and `-`. Its documentation string says what it does, in a button's hover text.
  Defining a handler again replaces it.
- It's called with two arguments, and what it returns is ignored. VALUE is the slider's new number, or the action's
  `value` (`nil` without one; JSON's `false` is `:false`). COMPONENT is the component it's called from, its properties
  now, as a plist.
- It runs in Emacs's only thread, so keep it quick: over 0.1 seconds, its component says how long it took.
- An error in it is said on the component, and the canvas goes on.

The agent can write one too ([below](#types-the-agent-makes)). A project's dashboard has handlers of its own, in its
file ([Project dashboards](dashboards.md#its-file)).

## Types the agent makes

When none of the types fits, the agent can write one: an Emacs Lisp file with one `agent-ui-define` and the
definitions it uses, like the example above. It writes a handler the same way, with one `agent-ui-define-handler`
instead. `agent-ui define FILE` (the MCP tool `define`) stages it:

1. **Checked.** Its forms are read, never evaluated. It must hold exactly one `agent-ui-define`, or one
   `agent-ui-define-handler`, with a name no type or handler has yet. Every other form must be a definition (`defun`,
   `defconst`, `defvar`, `defface` and the like) named after it, `agent-ui-NAME-...`, or a `require` of one of
   `agent-ui-staging-requires` (`cl-lib`, `subr-x`, `seq`, `map`, `pcase`, `rx`, `svg`). Nothing else: no `setq`, and no
   string with text properties (`#("..." ...)`: a `display` property's condition runs as the string is shown, in the
   review).
2. **Staged**: written to `agent-ui-staging-directory`, for your review. Nothing of it runs before you keep it: all of it
   is the agent's code (a `defvar`'s value, an `eval-when-compile` the compiler runs, its drawing). The reply says
   it's waiting; one staged again under the same name replaces the one waiting.

A message says the agent made one, and each canvas's header line lists what's waiting for your review. Keeping one
is your yes to its code, as you saw it in its preview: one not previewed yet, or changed since (staged again, or
its file written over), is shown (again) instead, for you to keep from there. Then it's:

1. **Checked** as when it was staged (only definitions named after it), its file read once: what's checked is what's
   compiled, loaded and kept.
2. **Compiled** by the byte compiler, with nothing written. Errors refuse it.
3. **Loaded**, and **its example drawn.** An example that doesn't draw refuses it. A handler has no example, and isn't
   called.
4. **Kept**: its file moves to `agent-ui-kept-directory`, loaded at each start from now on.

The agent that made it is told in its session's prompt (sent): kept, its example's drawing and the compiler's warnings,
by line; refused, why (its file stays for your review, nothing of it loaded); discarded, that too. After a restart, the
session that made one isn't known: nobody is told.

| Key | What it does |
|---|---|
| `R` (in a canvas), or `M-x agent-ui-review` | List the types and handlers waiting for your review, and which each is. |
| `RET` | Preview it, as its file says: what it is, its properties, its example, its code (a handler's: what it does and its code). Nothing of it runs. |
| `a` | Keep it as you saw it, asked first: compiled, loaded, its example drawn, its file moved to `agent-ui-kept-directory`. Not previewed, or changed since: previewed instead. |
| `x` | Discard it, asked first: its file is deleted. |
| `v` | Its code, read-only. |
| `q` | Close the list. |

- What's staged waits in `agent-ui-staging-directory`, after a restart too, listed for your review.
- What you kept is loaded when `agent-ui-mode` is first turned on. One that fails to load is reported, and the others
  still load.
- `agent-ui-staged-functions` and `agent-ui-kept-functions` run when one is staged or kept, and
  `agent-ui-type-reviewed-functions` with what the agent is told
  ([Customization](customization.md#hooks)).
