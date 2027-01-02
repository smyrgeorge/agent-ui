# A type of your own

Part of the agent-ui skill: read [SKILL.md](../SKILL.md) first.

When none of the types fits (a dial, a calendar, a seating plan...), write one: an Emacs Lisp file with **one**
`agent-ui-define`, and the definitions it uses, **each named after it** (`agent-ui-NAME-...`), nothing else (no
`setq`, no code run at load, no `#("..." ...)` strings with text properties; `require` only cl-lib, subr-x, seq, map,
pcase, rx, svg). Then `agent-ui define FILE`.
It's checked (its forms, its name) and staged: nothing of it runs yet. The reply says it's `waiting` for the user's
review: say what you made and why, and don't show it until then. Keeping it is the user's yes: it's compiled, loaded
and its `:example` drawn, and that drawing and the compiler's warnings come into your prompt; or why it couldn't be
kept (it doesn't compile, its example doesn't draw): fix it and define it again. Discarded, you're told too.

A handler (what a slider's or a button's `handler` names) is written and staged the same way: see the end.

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

- `:props`: `(NAME KIND DOC [:default V] [:required t])`, KIND one of `string`, `number`, `integer`, `boolean`,
  `list`, `any`, `(choice a b c)`. Each component is checked against them before it's drawn.
- `:text (lambda (PROPS CTX) ...)` returns a string, maybe with faces (`agent-ui-accent`, `agent-ui-muted`,
  `agent-ui-success`, `agent-ui-warning`, `agent-ui-error`, `bold`). PROPS: the properties, defaults filled; CTX:
  `:width` (columns: fit it), `:graphic`, `:tick` (counts up, for animations), `:char-width` and `:line-height`
  (pixels, for an SVG), `:colors` (a terminal's colours, 8, 16, 256, where known: few, don't tell things apart by
  colour alone), `:still` (a snapshot: draw no buttons, they'd do nothing there). `:text` is what a terminal shows:
  keep it readable there. Keep it quick: it runs in the user's Emacs, on each change.
- Optional: `:gui` (the same, for a graphic frame: a string with an SVG image, see `svg.el`), `:check` (more than
  each property's kind: signal with `agent-ui--fail`), `:append` (how lists grow), `:animated` (t, or a function of
  PROPS: whether, or the seconds until its drawing changes, `agent-ui-format-duration-wait` for a time shown),
  `:prepare` (the component as it's kept: what it notes as time passes), `:extend` (for a long one appended to: edits
  to its drawing instead of drawing it again; see docs/custom-types.md in Agent UI).
- Helpers: `agent-ui-pad`, `agent-ui-truncate`, `agent-ui-wrap`, `agent-ui-wrap-hanging` (a list item's or an indented
  line's rest under its text), `agent-ui-format-number`, `agent-ui-spinner`,
  `(agent-ui-button-row BUTTONS WIDTH)` (buttons on a line, broken between them to the width: never one line wider);
  badges: `(agent-ui-pill LABEL CTX :face F :filled t :count N)` a rounded tag, `(agent-ui-pie FRACTION CTX FACE)` a
  pie (their text in a terminal, an SVG over it in the GUI). For a type
  that asks the user (picks, a note, an answer into your prompt): `agent-ui-ask-pick-button`, `agent-ui-ask-mark`,
  `agent-ui-ask-all-none`, `agent-ui-ask-note-button`, `agent-ui-ask-answer-button`, `agent-ui-ask-answered-line`,
  its state in the component's `selected`, `note-text`, `answered` (see docs/custom-types.md in Agent UI).

## A handler of your own

For a slider or a button that controls something in the user's Emacs at once, without you: a file with **one**
`agent-ui-define-handler`, its other definitions named `agent-ui-NAME-...`, under the same rules. `agent-ui define FILE`
stages it: the reply has `handler`, its name, and the user reviews it (`R`). You're told once they keep or discard it.

```elisp
;;; knot-spin.el --- Agent UI handler knot-spin -*- lexical-binding: t; -*-

(agent-ui-define-handler knot-spin
  "Spin of the 3D knot."
  (lambda (value _component) (my/knot :spin value)))
```

```sh
agent-ui show '{"id":"spin","type":"slider","label":"Spin","min":-5,"max":10,"value":1,"handler":"knot-spin","actions":[{"label":"Reset","handler":"knot-spin","value":0}]}'
```

- Called with VALUE (the slider's number; the action's `value`, any JSON, `nil` without one, `false` as `:false`) and
  COMPONENT (its properties now, a plist). What it returns is ignored.
- A slider calls it at the first move, then at most every 0.25 s, always with the last value in the end. Your `update`
  of its `value` doesn't call it.
- Quick, never waiting: Emacs is frozen while it runs (over 0.1 s, said on the component). Its error is said there too.
- A name a type or a handler already has is refused. Until it's kept, a component naming it says it isn't defined.
- A dashboard's own go in its file, no `define`: [dashboards.md](dashboards.md).
