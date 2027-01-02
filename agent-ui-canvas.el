;;; agent-ui-canvas.el --- The canvas: a buffer of components drawn in place  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S. <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-5
;; URL: https://github.com/smyrgeorge/agent-ui

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Agent UI's canvas: a buffer per agent session holding the components it
;; shows, in the order shown, each redrawn in place when it changes.
;;
;; Each component is the text between two markers, a blank line after it.  A new
;; component is drawn at once; an update marks it dirty, and a timer redraws the
;; dirty ones `agent-ui-redraw-delay' later, so a stream of updates costs a
;; few redraws.  Its window resized, all of it is drawn again once the size
;; settles, not at each width a dragged border goes through.  Animated
;; components (a spinner) are redrawn by a timer of the
;; canvas while there are any.  Components are checked when given: a wrong one is
;; an error to the caller, not a drawing.  A canvas may be divided in sections,
;; each under its divider, and a session's canvas shown in another's section
;; (see SECTIONS below).

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'agent-ui-core)

;; ====== VARIABLES ======

(defcustom agent-ui-redraw-delay 0.1
  "Seconds between a component's update and its redraw.
Updates within it are drawn together."
  :type 'number :group 'agent-ui)

(defcustom agent-ui-animation-interval 0.15
  "Seconds between frames of animated components (a spinner)."
  :type 'number :group 'agent-ui)

(defcustom agent-ui-animation-share 0.1
  "The share of the time an animated component's frames may take.
One whose frame takes longer than this share of the time until its next
\(a panel of a spinner beside a big table, a chart redrawn each frame) is
drawn less often: its next frame waits until its last one's time (its
drawing and Emacs's redisplay of it, a garbage collection in them not
counted) is this share of the time since, a second at most.  Emacs then
isn't kept busy by an animation, whatever it draws."
  :type 'number :group 'agent-ui)

(defcustom agent-ui-default-width 80
  "The width components are drawn at while their canvas was never in a window.
Out of one it was in, they're drawn for that window, as it's most likely
shown there again."
  :type 'natnum :group 'agent-ui)

(defcustom agent-ui-max-components 100
  "The most components a canvas holds; showing one more is an error."
  :type 'natnum :group 'agent-ui)

(defcustom agent-ui-default-canvas "default"
  "The canvas used when none is named."
  :type 'string :group 'agent-ui)

(declare-function agent-ui-pane-display "agent-ui-pane" (canvas))
(declare-function agent-ui-source-check "agent-ui-source" (source))
;; Only in an Emacs built with images: called if it's there.
(declare-function image-flush "ext:image.c")
(declare-function image-cache-size "ext:image.c")

(defcustom agent-ui-display-function #'agent-ui-pane-display
  "Called with a canvas's buffer when a new component is shown in it.
That's while it's in no window (the minibuffer open: once it's closed):
shows it, without selecting it.  By default, in its session's pane
\(`agent-ui-pane-display'); `agent-ui-display-canvas' shows it as
`display-buffer' would.  A package showing some canvases its own way
adds to `agent-ui-display-functions' instead."
  :type 'function :group 'agent-ui)

(defvar agent-ui-display-functions nil
  "Called in turn with a canvas's buffer to show, until one returns non-nil.
That one has shown it, or keeps it out of windows on purpose (a package's
own canvases, such as its agents'); none did: `agent-ui-display-function'
shows it.  A package adds to it with `add-hook' rather than wrapping
`agent-ui-display-function': two packages each wrapping whatever is there
wrap each other, once one takes it over again, and no canvas opens.")

(defvar agent-ui-canvas-hook nil
  "Run in a canvas's buffer once it's made.")

(defconst agent-ui--canvas-handlers
  '(agent-ui-review--canvas-header agent-ui--persist-closing-h agent-ui--link-session
    agent-ui--persist-kept-h)
  "Agent UI's own, called first where `agent-ui-canvas-hook' runs:
its review's header (agent-ui-review.el, once loaded), its saving as
it closes and what was saved before (agent-ui-persist.el), its session
\(agent-ui-agent.el).")

(defvar agent-ui-check-source-function #'agent-ui-source-check
  "Called with a component's :source: an error if it's wrong.")

(defvar agent-ui-shown-functions nil
  "Called in a canvas with a component's id and itself, once it's shown.
It's new, or shown again.")

(defconst agent-ui--shown-handlers
  '(agent-ui-source--start agent-ui--persist-shown-h agent-ui--pane-shown-h
    agent-ui--reveal-question-h agent-ui--focus-question-h)
  "Agent UI's own, called first where `agent-ui-shown-functions' runs:
its source started (agent-ui-source.el), its saving
\(agent-ui-persist.el), its pane (agent-ui-pane.el), a question shown
\(agent-ui-agent.el).")

(defvar agent-ui-changed-hook nil
  "Run in a canvas when its components change.
They're shown, updated, appended to, removed, cleared; not when the
canvas closes, nor for an update or append leaving one as it was.")

(defconst agent-ui--changed-handlers
  '(agent-ui--finished-check agent-ui--persist-later agent-ui--pane-changed-h
    agent-ui--close-answered-h agent-ui--question-changed-h agent-ui--check-untitled)
  "Agent UI's own, called first where `agent-ui-changed-hook' runs:
finished components (agent-ui-finished.el), its saving
\(agent-ui-persist.el), its pane (agent-ui-pane.el), its questions
\(agent-ui-agent.el), its title (agent-ui-canvas.el).")

(defvar agent-ui-cleared-hook nil
  "Run in a canvas once it's cleared (every component removed at once).")

(defconst agent-ui--cleared-handlers
  '(agent-ui--persist-cleared-h agent-ui--title-cleared)
  "Agent UI's own, called first where `agent-ui-cleared-hook' runs:
its saving (agent-ui-persist.el), its title (agent-ui-canvas.el).")

(defvar agent-ui-title-changed-hook nil
  "Run in a canvas once its title changed (`agent-ui-canvas-title').
Its lone panel's, come, changed or gone; the one an agent gave it, given
or taken back (`agent-ui-set-title').  Its view's bar names it again.")

(defconst agent-ui--title-changed-handlers
  '(agent-ui--persist-later agent-ui--pane-retitle)
  "Agent UI's own, called first where `agent-ui-title-changed-hook' runs:
its saving (agent-ui-persist.el), its pane (agent-ui-pane.el).")

(defvar agent-ui-removed-functions nil
  "Called in a canvas with a component's id once it's gone.
It's removed, or its canvas killed.")

(defconst agent-ui--removed-handlers
  '(agent-ui-slider--removed agent-ui-handler--removed agent-ui-source-stop)
  "Agent UI's own, called first where `agent-ui-removed-functions' runs:
a slider's (agent-ui-slider.el, once loaded), its handler's calls
\(agent-ui-handler.el, once loaded), its source stopped
\(agent-ui-source.el).")

(defvar agent-ui-close-emptied-functions nil
  "Called with a canvas left without components, its panes closed.
That's cleared, or its last one removed.  Non-nil from one: it's killed
too, gone from the windows' tabs (agent-ui-agent.el: a session's other
canvas); else it stays.  The first one's.")

(defconst agent-ui--close-emptied-handlers
  '(agent-ui--close-emptied-p)
  "Agent UI's own, called first where `agent-ui-close-emptied-functions' runs:
a session's canvas kept (agent-ui-agent.el).")

(defvar agent-ui-footer-functions nil
  "Called in a canvas with a component's id and the width it's drawn at (nil:
any), as it's drawn: lines to draw under it, that wide at most (the
canvas's, not the component's: a finished one's countdown), or nil.  The first
one's are drawn.")

(defconst agent-ui--footer-handlers
  '(agent-ui-source--footer agent-ui--closing-footer)
  "Agent UI's own, called first where `agent-ui-footer-functions' runs:
a source waiting for the user's yes (agent-ui-source.el), a finished
component's countdown (agent-ui-finished.el).")

(cl-defstruct (agent-ui--entry (:constructor agent-ui--make-entry))
  "A component of a canvas: its key (ID: its id, SECTION/ID in a section, see
SECTIONS below), itself (a plist, its own id in it), where it's drawn, and
what's drawn there: (COMPONENT WIDTH GRAPHIC FOOTER UNTITLED), its type's
:extend editing it (FOOTER: a line drawn under it, `agent-ui-footer-functions';
UNTITLED: its title not drawn, `agent-ui-canvas-title');
SHOWN, it as it was shown, before updates and its sources' changes (its
data left out: what a dashboard saved from it keeps); PART, in a section
hosting a session's canvas, the session's other canvas it was shown on
\(\"ask\"), nil for its own; MEMO, the drawings of its parts its
animation's frames reuse (`agent-ui-memo'), their checks (`agent-ui-check'),
its last frame's, when its next may be drawn (`agent-ui-animation-share') and
when its drawing changes next (`agent-ui-animated-wait'), until it's drawn
otherwise."
  id component start end drawn shown part memo)

(defvar-local agent-ui--canvas-name nil "This canvas's name.")
(defvar-local agent-ui--entries nil "This canvas's components, by id.")
(defvar-local agent-ui--order nil "This canvas's components' ids, in order.")
(defvar-local agent-ui--emptied nil
  "Non-nil once this canvas was emptied (`agent-ui--close-if-empty').")
(defvar-local agent-ui--dirty nil "Ids of the components to redraw.")
(defvar-local agent-ui--redraw-timer nil)
(defvar-local agent-ui--resize-timer nil
  "Draws the canvas for its window's size once that settles, or nil.
See `agent-ui--size-changed'.")
(defvar-local agent-ui--animation-due nil
  "When this canvas's next animation frame is due, nil if it's not animated.
A `float-time': 0 at the animation clock's next tick (`agent-ui--clock');
later than that while none of its components changes sooner
\(`agent-ui-animated-wait'), until a change brings it back
\(`agent-ui--animate').")
(defvar-local agent-ui--animated nil
  "This canvas's animated components' ids, as of its last change.")
(defvar-local agent-ui--tick 0 "Counts animation frames.")
(defvar-local agent-ui--width nil "The width its components were drawn at.")
(defvar-local agent-ui--last-window nil
  "The context of the window it was last drawn for, its tick aside, or nil.
Out of a window, it's drawn for that one (see OUT OF ITS WINDOW).")
(defvar-local agent-ui--cell nil
  "The size of a character cell its components were drawn for, in pixels:
\(WIDTH HEIGHT) (their images, their glyphs evened out are sized from it).")
(defvar-local agent-ui--counter 0 "For ids made for components shown without one.")
(defvar-local agent-ui-canvas-name nil
  "A name of its own the canvas goes by where its name shows (its tab:
Agent UI: NAME), set by what made it: a project dashboard's, its name.
Its lone panel's title is then drawn in the panel's top border, not given
to its tab (see A LONE PANEL'S TITLE).")
(defvar-local agent-ui--given-title nil
  "The title an agent gave the canvas (`agent-ui-set-title'), or nil.
Its view's bar and its tab say it unless it shows a lone panel (see A
TITLE GIVEN).")
(defvar-local agent-ui--untitled nil
  "The canvas's lone panel and its title, as last seen: (ID . TITLE).
Not drawn on it (see `agent-ui-canvas-title'); nil: none.")
(defvar-local agent-ui--hidden nil
  "Why the canvas's pane couldn't open (an error's message), until it does.")
(defvar-local agent-ui--sections nil
  "This canvas's sections, in their order.
They are `agent-ui--section's (see SECTIONS below).")
(defvar-local agent-ui--dirty-sections nil "Names of the sections whose dividers to redraw.")

(defvar agent-ui--in-section nil
  "The section of the components being shown, changed or looked at in a canvas.
Its name; nil, the canvas's own (outside its sections), or components
given by their keys (see SECTIONS below).")

(defvar agent-ui--in-part nil
  "The session's other canvas a component is shown on, while it is shown.
That's in the section hosting a session's canvas (`agent-ui-host'):
\"ask\" for one, nil for its own.")

(defvar agent-ui--hosts nil
  "The canvases shown in a section of another (`agent-ui-host').
It's ((NAME BUFFER . SECTION)...).")

;; ====== THE BUFFER ======

(defvar-keymap agent-ui-canvas-mode-map
  :doc "Keys of an Agent UI canvas.
Its commands are its parts' (quoted: defined in the files after this one)."
  "g" #'agent-ui-canvas-redraw
  "q" 'agent-ui-quit
  "a" 'agent-ui-send-component
  "b" 'agent-ui-report-bug
  "c" 'agent-ui-comment
  "d" 'agent-ui-uncomment
  "s" 'agent-ui-table-sort
  "x" 'agent-ui-drop-item
  "e" 'agent-ui-edit-item
  "K" 'agent-ui-move-item-up
  "J" 'agent-ui-move-item-down
  "M-<up>" 'agent-ui-move-item-up
  "M-<down>" 'agent-ui-move-item-down
  "R" 'agent-ui-review
  "r" 'agent-ui-dashboard-reload
  "S" 'agent-ui-save-dashboard
  "E" 'agent-ui-export-pdf
  "u" 'agent-ui-pane-toggle)

;; Those of the parts loaded only when first used (agent-ui.el).
(autoload 'agent-ui-send-component "agent-ui-snapshot"
  "Put the component at point into the prompt of the canvas's session." t)
(autoload 'agent-ui-export-pdf "agent-ui-snapshot"
  "CANVAS (the one here), as it shows now, saved as a PDF." t)
(autoload 'agent-ui-report-bug "agent-ui-bug"
  "Report a bug in Agent UI." t)
(autoload 'agent-ui-review "agent-ui-review"
  "List the component types the agent made, to keep or discard." t)

(define-derived-mode agent-ui-canvas-mode special-mode "Agent UI"
  "What a coding agent shows: its components, updated as they change.

\\{agent-ui-canvas-mode-map}"
  (setq-local truncate-lines t
              ;; Its lines are cut, not wrapped, and left to right (its
              ;; layout: a border's left side on the left): said so, Emacs
              ;; redisplays only what changed.  With either open (word-wrap
              ;; on, Doom's default; a paragraph's direction looked up),
              ;; every line in sight was laid out again at each change, an
              ;; animation's frame, their images looked up again.
              word-wrap nil
              bidi-paragraph-direction 'left-to-right
              buffer-undo-list t
              cursor-in-non-selected-windows nil)
  (setq agent-ui--entries (make-hash-table :test #'equal))
  (add-hook 'window-size-change-functions #'agent-ui--size-changed nil t)
  (add-hook 'window-buffer-change-functions #'agent-ui--shown nil t)
  (add-hook 'text-scale-mode-hook #'agent-ui--text-scaled nil t)
  (add-hook 'kill-buffer-hook #'agent-ui--stop-timers nil t))

(defun agent-ui-canvas-buffer-name (name)
  "The name of the buffer of the canvas named NAME."
  (format "Agent UI: %s" name))

(defconst agent-ui-canvas-separator " / "
  "Between a canvas's name and the name of another canvas of its session.")

(defun agent-ui-check-canvas-part (part)
  "PART if it's a fit name for another canvas of a session (\"tests\");
else an error."
  (unless (and (stringp part) (<= 1 (length part) 40)
               (string-match-p "\\`[[:alnum:]][[:alnum:] _.-]*\\'" part))
    (agent-ui--fail "canvas: a name of letters, digits, spaces, _ . or -, up to 40, not %s"
                    (agent-ui--show-value part)))
  part)

(defun agent-ui-sub-canvas (canvas part)
  "The name of CANVAS's other canvas PART (\"SESSION / tests\").
CANVAS itself when PART is nil or empty."
  (if (or (null part) (equal part ""))
      canvas
    (concat canvas agent-ui-canvas-separator (agent-ui-check-canvas-part part))))

(defun agent-ui-canvas (&optional name)
  "The canvas named NAME (default `agent-ui-default-canvas'), its buffer.
Made if there's none."
  (let* ((name (or name agent-ui-default-canvas))
         (buffer (get-buffer-create (agent-ui-canvas-buffer-name name))))
    (with-current-buffer buffer
      (unless (derived-mode-p 'agent-ui-canvas-mode)
        (agent-ui-canvas-mode)
        (setq agent-ui--canvas-name name)
        (agent-ui--top-line)
        (agent-ui--run-hook agent-ui--canvas-handlers 'agent-ui-canvas-hook)))
    buffer))

;; ITS TOP LINE
;; A canvas starts with an empty line of its own, no component's: where the
;; cursor is when it opens.  Its first component may start with an image (stats'
;; tiles, a chart, a lone panel), and a box cursor on an image frames the
;; whole of it.  Under its bar or tab, a line of room too, as between its
;; components.  Made with it, put back when it's cleared.
(defun agent-ui--top-line ()
  "The current canvas's top line (see above), the cursor on it."
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char (point-min))
      (insert "\n")))
  (goto-char (point-min)))

(defun agent-ui--start ()
  "Where the current canvas's components start: under its top line."
  (min (point-max) (1+ (point-min))))

(defun agent-ui-canvas-shows-p (buffer)
  "Whether canvas BUFFER shows something.
A component, a section (its top line alone is nothing)."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (derived-mode-p 'agent-ui-canvas-mode)
              (or agent-ui--order agent-ui--sections)
              t))))

(defun agent-ui-canvases ()
  "The canvases' buffers."
  (seq-filter (lambda (b) (eq (buffer-local-value 'major-mode b) 'agent-ui-canvas-mode))
              (buffer-list)))

(defun agent-ui--buffer (canvas &optional create)
  "CANVAS's buffer: CANVAS a buffer, a canvas's name, or nil (the default);
a canvas shown in a section of another (`agent-ui-host'), that one's.  A
canvas by name that isn't there: made if CREATE, else an error (only
showing a component makes one: looking at one doesn't)."
  (car (agent-ui--target canvas nil create)))

(defun agent-ui--target (canvas &optional section create)
  "Where CANVAS's components are: (BUFFER SECTION PART).
CANVAS a buffer, a canvas's name, or nil (see `agent-ui--buffer');
SECTION one of its sections (nil: its own components), an error if it
hasn't it; CREATE non-nil makes CANVAS if there's none.  A canvas shown
in a section of another (`agent-ui-host'): that one's buffer and
section, PART the session's other canvas it is (\"ask\" for
\"SESSION / ask\"), nil for its own."
  (if-let* ((hosted (agent-ui--hosted canvas)))
      (if section
          (agent-ui--fail "canvas %s is shown in section %s of canvas %s: it has no sections"
                          canvas (nth 1 hosted) (buffer-local-value 'agent-ui--canvas-name (car hosted)))
        hosted)
    (let ((buffer (agent-ui--canvas-buffer canvas create)))
      (when section
        (with-current-buffer buffer
          (unless (agent-ui--find-section section)
            (agent-ui--fail "canvas %s has no section %s; its sections: %s"
                            agent-ui--canvas-name (agent-ui--show-value section)
                            (if agent-ui--sections
                                (mapconcat #'agent-ui--section-name agent-ui--sections ", ")
                              "none")))))
      (list buffer section nil))))

(defun agent-ui--canvas-buffer (canvas create)
  "CANVAS's own buffer (see `agent-ui--buffer'): not another's it's shown in.
CREATE non-nil makes it if there's none."
  (if (bufferp canvas)
      (if (and (buffer-live-p canvas)
               (eq (buffer-local-value 'major-mode canvas) 'agent-ui-canvas-mode))
          canvas
        (agent-ui--fail "%S isn't a live canvas" canvas))
    (let* ((name (or canvas agent-ui-default-canvas))
           (buffer (get-buffer (agent-ui-canvas-buffer-name name))))
      (cond
       ((and buffer (eq (buffer-local-value 'major-mode buffer) 'agent-ui-canvas-mode)) buffer)
       (create (agent-ui-canvas name))
       (t (agent-ui--fail "canvas %s has no components yet" name))))))

(defun agent-ui--live-canvas-p (canvas)
  "Whether CANVAS (see `agent-ui--buffer') is there."
  (condition-case nil (and (agent-ui--buffer canvas) t) (agent-ui-error nil)))

(defmacro agent-ui--within (spec &rest body)
  "Run BODY in the buffer of the canvas SPEC says.
SPEC is (CANVAS SECTION [CREATE]) as `agent-ui--target' takes them,
`agent-ui--in-section' its section (and `agent-ui--in-part'): an error
if it isn't there."
  (declare (indent 1))
  (let ((target (make-symbol "target")))
    `(let* ((,target (agent-ui--target ,@spec))
            (agent-ui--in-section (nth 1 ,target))
            (agent-ui--in-part (nth 2 ,target)))
       (with-current-buffer (car ,target) ,@body))))

(defmacro agent-ui--in (canvas &rest body)
  "Run BODY in CANVAS's buffer (see `agent-ui--buffer').
In its section if it's shown in another's (`agent-ui--within'): an
error if it isn't there."
  (declare (indent 1))
  `(agent-ui--within (,canvas nil) ,@body))

(defvar agent-ui-share-window-functions nil
  "Called with a canvas's buffer about to be shown.
A window to show it in, a tab there beside what it shows
\(agent-ui-agent.el: another canvas of its session's), or nil: a window
of its own.  The first one's.")

(defconst agent-ui--share-window-handlers
  '(agent-ui--session-window)
  "Agent UI's own, called first where `agent-ui-share-window-functions' runs:
its session's window (agent-ui-agent.el).")

(defvar agent-ui--restoring)            ; agent-ui-persist.el's: canvases coming back

(defun agent-ui-display-canvas (buffer)
  "Show BUFFER, a canvas, in another window, without selecting it.
In the window `agent-ui-share-window-functions' gives, a tab there
\(coming back with its session: behind what it shows), else in one of
its own."
  (if-let* ((window (agent-ui--run-hook-until-success agent-ui--share-window-handlers 'agent-ui-share-window-functions buffer)))
      (agent-ui--display-in buffer window (bound-and-true-p agent-ui--restoring))
    (display-buffer buffer '(nil (inhibit-same-window . t)))))

(defun agent-ui--display-in (buffer window &optional behind)
  "BUFFER shown in WINDOW, what it showed kept as a tab.
That's its previous buffers; BEHIND: a tab behind it, what it showed
still shown.  Not where the window manager (tiling) would put it:
there, as asked."
  (let ((before (window-buffer window))
        (display-buffer-overriding-action '(nil . nil)))
    (display-buffer buffer `((display-buffer-use-some-window)
                             (some-window . ,(lambda (_buffer _alist) window))
                             (inhibit-same-window . nil)))
    (when (and behind (buffer-live-p before) (eq (window-buffer window) buffer))
      (set-window-buffer window before))
    window))

;; ====== WHILE THE MINIBUFFER IS OPEN ======
;; A canvas's pane opened while the minibuffer is open took another pane's
;; place (tiling steps aside then, Emacs reusing a window), and a question
;; taking the focus took the keys typed there.  Both wait for it to close.

(defvar agent-ui--after-minibuffer nil
  "What waits for the minibuffer to close.
Functions of no argument, the latest first.")

(defun agent-ui-after-minibuffer (function)
  "Call FUNCTION (of no argument) now.
While the minibuffer is open: once it's closed (see above)."
  (if (not (active-minibuffer-window))
      (funcall function)
    (push function agent-ui--after-minibuffer)
    (add-hook 'minibuffer-exit-hook #'agent-ui--minibuffer-exit-h)))

(defun agent-ui--minibuffer-exit-h ()
  "The minibuffer closing.
What waits for it called just after (it's still open while this hook
runs)."
  (remove-hook 'minibuffer-exit-hook #'agent-ui--minibuffer-exit-h)
  (run-with-timer 0 nil #'agent-ui--minibuffer-closed))

(defun agent-ui--minibuffer-closed ()
  "What waits for the minibuffer called, in order.
Waiting again while another is still open (one opened from it)."
  (let ((waiting (reverse agent-ui--after-minibuffer)))
    (setq agent-ui--after-minibuffer nil)
    (dolist (function waiting)
      (with-demoted-errors "Agent UI: %S"
        (agent-ui-after-minibuffer function)))))

(defun agent-ui-display (canvas)
  "CANVAS, a canvas's buffer, shown as Agent UI shows one in no window.
By the first of `agent-ui-display-functions' to return non-nil; none did:
by `agent-ui-display-function'.  That bound to `ignore' (a change drawn,
not to be seen yet): nothing, those functions not called either.  For
example, a canvas of yours brought back as Agent UI would:

  (unless (get-buffer-window canvas t)
    (agent-ui-display canvas))"
  (unless (eq agent-ui-display-function #'ignore)
    (or (run-hook-with-args-until-success 'agent-ui-display-functions canvas)
        (funcall agent-ui-display-function canvas))))

(defun agent-ui--display (buffer)
  "BUFFER, a canvas in no window, shown (`agent-ui-display').
While the minibuffer is open, once it's closed, if it's still in none.
Its pane not opening (tiling's \"No room for another pane\") isn't an error: its
components are drawn and go on, it's said (`agent-ui--hidden'), and tried
again at its next change."
  (let ((display agent-ui-display-function))
    (agent-ui-after-minibuffer
     (lambda ()
       (when (and (buffer-live-p buffer) (not (get-buffer-window buffer t)))
         ;; The current buffer kept: what showed it may have deleted the
         ;; selected window (another selected, its buffer current), and the
         ;; canvas's new component was then drawn there (a session's start
         ;; replaced by it).
         (let ((hidden (condition-case err
                           (progn (save-current-buffer
                                    (let ((agent-ui-display-function display))
                                      (agent-ui-display buffer)))
                                  nil)
                         (error (error-message-string err)))))
           (with-current-buffer buffer
             (when (and hidden (not agent-ui--hidden))
               (message "%s" (format "%s can't be shown (%s): it opens at its next change, once there's room"
                                     (buffer-name) hidden)))
             (setq agent-ui--hidden hidden))))))))

(defun agent-ui--show-if-hidden ()
  "The current canvas shown, if its pane couldn't open before.
That's if it's still in no window (room made since)."
  (when (and agent-ui--hidden (not (agent-ui--window)))
    (agent-ui--display (current-buffer))))

;; ====== DRAWING ======

;; IN A TERMINAL AND THE GUI AT ONCE
;; A canvas is drawn for one window: the frame it's in decides how (see
;; `agent-ui--context').  Shown in a graphic frame and a terminal's at once
;; (an Emacs server, emacsclient -c and -t), it was drawn for the selected
;; one's: the GUI's drawings, when it was, showed their text in the
;; terminal ("chart" where a chart is), and its glyphs evened out with
;; spaces as wide as pixels say (`agent-ui-even-glyphs'), a column a pixel
;; there: lines tens of columns wide.  A terminal's window, if one shows
;; it, comes first: its text drawings show in both.
(defun agent-ui--window ()
  "Return a window showing the current canvas, a terminal's first.
A terminal's, else the selected frame's first (see IN A TERMINAL AND
THE GUI AT ONCE)."
  (or (seq-find (lambda (window) (not (display-graphic-p (window-frame window))))
                (get-buffer-window-list (current-buffer) nil 'visible))
      (get-buffer-window (current-buffer))
      (get-buffer-window (current-buffer) t)))

;; WHERE IT'S SEEN
;; A canvas in a window isn't always seen: its frame iconified or made
;; invisible (Emacs doesn't draw it), a component of a folded section
;; hidden, one out of its window's start and end scrolled away.  An
;; animation's frames drew them all the same, a spinner's SVG 7 times a
;; second for nobody.  Its frames draw what's seen alone.
(defun agent-ui--seen-ranges ()
  "Where the current canvas is seen: its windows' (START . END).
Those of its windows on frames visible (`frame-visible-p'): not
iconified, nor made invisible.  For example, a window showing its text
from 1 to 900: ((1 . 900)).  nil when none is."
  (mapcar (lambda (window) (cons (window-start window) (window-end window t)))
          (seq-filter (lambda (window) (eq (frame-visible-p (window-frame window)) t))
                      (get-buffer-window-list (current-buffer) nil t))))

(defun agent-ui--seen-p (start end ranges)
  "Whether some of START..END of the current canvas is in one of RANGES.
RANGES as `agent-ui--seen-ranges' gives them.  For example, 1200..1300
with ((1 . 900)): nil, scrolled out of its window."
  (seq-some (pcase-lambda (`(,from . ,to))
              (and (< start to) (> (max end (1+ start)) from)))
            ranges))

(defun agent-ui--folded-p (key)
  "Whether the component of KEY is in a folded section of the current canvas.
There it's hidden, its divider alone shown."
  (when-let* ((section (agent-ui--find-section (agent-ui-key-section key))))
    (agent-ui--section-folded section)))

;; OUT OF ITS WINDOW
;; A canvas no window shows (another tab in its pane, another workspace)
;; still changes: a workflow run's boxes every second.  Drawn then at
;; `agent-ui-default-width', it showed that drawing as it was shown again,
;; then all of it drawn again for its window: its panels widening, each
;; time.  It's drawn for the window it was last in instead, where it's
;; most likely shown again: shown there, nothing to draw again.  One never
;; in a window is drawn at the default width, and for its window as it's
;; first shown (`agent-ui--shown').
(defun agent-ui--context ()
  "The context the current canvas's components are drawn in (`agent-ui-context').
For the window showing it; in none, for the one it was last in (see OUT
OF ITS WINDOW)."
  (let ((window (agent-ui--window)))
    (apply #'agent-ui-context :tick agent-ui--tick
           (if window
               (setq agent-ui--last-window (agent-ui--window-context window))
             (or agent-ui--last-window (agent-ui--window-context nil))))))

(defun agent-ui--window-context (window)
  "The current canvas's context in WINDOW, its tick aside: a plist.
Its width, its frame's graphics and colours, its cells and font, as
`agent-ui-context' takes them: (:width 120 :graphic t :char-width 8 ...).
WINDOW nil: the selected frame's, at `agent-ui-default-width'."
  (let ((frame (if window (window-frame window) (selected-frame)))
        (font (agent-ui--font-metrics window)))
    (list :width (if window
                     (max 10 (agent-ui-window-columns window))
                   agent-ui-default-width)
          :graphic (display-graphic-p frame)
          ;; How many colours: a terminal's 8 shows no spinner's glow.
          :colors (display-color-cells frame)
          ;; Its cells as its window shows them: scaled with its text (C-x C-+).
          :char-width (if window (window-font-width window) (frame-char-width frame))
          :line-height (if window (window-font-height window) (frame-char-height frame))
          ;; Its text's font, as the window shows it: its size and ascent.
          :font-size (car font)
          :font-ascent (cdr font))))

(defun agent-ui--font-metrics (window)
  "The current canvas's text's font as WINDOW shows it.
\(SIZE . ASCENT) in pixels, or nil (not in a window, empty, a terminal)."
  (when-let* ((window window)
              ((window-live-p window))
              ;; font-at signals for a window showing another buffer.
              ((eq (window-buffer window) (current-buffer)))
              ((display-graphic-p (window-frame window)))
              ((> (buffer-size) 0))
              ;; Its first character, its top line's.
              (font (font-at (point-min) window))
              (info (query-font font)))
    (cons (aref info 2) (aref info 4))))

(defun agent-ui--places-in (start end)
  "Point, the mark, and the windows' points and starts within START..END.
Those of the windows showing this buffer: ((WHAT LINE . COLUMN)...),
WHAT nil (point), `mark', a window (its point) or (start . WINDOW);
LINE counted from START's line.  (The mark too: left to fall to the
text's start, a region
in it, text being selected, stretched to it.)"
  (cl-flet ((place (what pos)
              (and (<= start pos end)
                   (save-excursion
                     (goto-char pos)
                     (cons what (cons (count-lines start (line-beginning-position)) (current-column)))))))
    (delq nil (cons (place nil (point))
                    (cons (and (mark t) (place 'mark (mark t)))
                          (mapcan (lambda (w) (list (place w (window-point w))
                                                    (place (cons 'start w) (window-start w))))
                                  (get-buffer-window-list (current-buffer) nil t)))))))

(defun agent-ui--restore-places (places start end)
  "PLACES (`agent-ui--places-in') put back in START..END.
At their line and column there (its last line at most)."
  (pcase-dolist (`(,what ,line . ,column) places)
    (let ((pos (save-excursion
                 (goto-char start)
                 (forward-line line)
                 (when (> (point) end) (goto-char end))
                 (move-to-column column)
                 (min (point) end))))
      (pcase what
        ('nil (goto-char pos))
        ;; Where it was, as active (or not) as it was.
        ('mark (set-marker (mark-marker) pos))
        (`(start . ,window) (set-window-start window (save-excursion (goto-char pos) (line-beginning-position)) t))
        (window (set-window-point window pos))))))

(defun agent-ui--even (text)
  "TEXT as the canvas shows it, its glyphs as wide as their columns.
That's if the canvas is in the GUI (its window's frame, else the
selected one; a terminal's window first, see IN A TERMINAL AND THE GUI
AT ONCE): `agent-ui-even-glyphs'."
  (let* ((window (agent-ui--window))
         (frame (if window (window-frame window) (selected-frame))))
    (cond ((not (display-graphic-p frame)) text)
          ((eq frame (selected-frame)) (agent-ui-even-glyphs text))
          (t (with-selected-frame frame (agent-ui-even-glyphs text))))))

(defun agent-ui--drawn-at (ctx &optional drawing)
  "The current canvas drawn at CTX's width, for its cells, from now.
What was drawn at another (a new component, a section's divider, drawn at
once while the canvas was in no window, at the default width), or for
other cells (the GUI's, now in a terminal: see IN A TERMINAL AND THE GUI
AT ONCE), all drawn again soon.  Not DRAWING, the entry or section drawn
at it now: an animation's frame at its window's new width drew its
component again with the others (a panel's progress bar, its frame slow
enough for that redraw's timer to run in its redisplay)."
  (let ((width (plist-get ctx :width))
        (cell (agent-ui--cell-size ctx)))
    (when (or (and agent-ui--width (not (equal width agent-ui--width)))
              (and agent-ui--cell (not (equal cell agent-ui--cell))))
      (agent-ui--dirty-all drawing))
    (setq agent-ui--width width
          agent-ui--cell cell)))

;; A LONE PANEL'S TITLE
;; A canvas showing one component only, a panel with a title, has the
;; title in its view's bar (agent-ui-pane.el; a pane of its
;; own: its tab), not drawn over the panel too: two headings for one thing.
;; A second component shown, a section: drawn over it again, the bar the
;; canvas's name.  Its snapshot, its PDF and what's sent to the prompt keep
;; it: drawn by `agent-ui-render' as ever (in its top border, if it has
;; one).  A canvas with a name of its own (`agent-ui-canvas-name': a project
;; dashboard) goes by it, in its tab (Agent UI: alerts) and its view's bar
;; (a title a sentence long made its tab as long): its lone panel's title is
;; drawn as any panel's, in its top border (╭─ TITLE ───╮, see
;; agent-ui-panel.el), or over it without a border.
;;
;; A TITLE GIVEN
;; A canvas showing more than a lone panel has no title of its own: its bar
;; said Canvas (the session's), or its name (tests).  An agent gives it one
;; (`agent-ui-set-title', agent-ui title TEXT): its bar and its tab say it
;; then, whatever it shows, but a lone panel, whose title is more precise
;; (it names all there is).  Cleared, the canvas loses it with its
;; components; kept with them (agent-ui-persist.el).  A canvas with a name of
;; its own goes by it: it takes none.

(defun agent-ui--lone-panel ()
  "The current canvas's lone panel (see above).
It's (ID . TITLE) if it has no sections and one component only, a panel
with a title (its newlines spaces); else nil."
  (when-let* (((null agent-ui--sections))
              ((null (cdr agent-ui--order)))
              (id (car agent-ui--order))
              (entry (gethash id agent-ui--entries))
              (component (agent-ui--entry-component entry))
              ((equal (plist-get component :type) "panel"))
              (title (plist-get component :title))
              ((stringp title))
              ((not (string-blank-p title))))
    (cons id (string-trim (replace-regexp-in-string "[\n\r]+" " " title)))))

(defun agent-ui--canvas-p (buffer)
  "Non-nil if BUFFER is a live canvas buffer."
  (and (buffer-live-p buffer) (eq (buffer-local-value 'major-mode buffer) 'agent-ui-canvas-mode)))

(defun agent-ui-canvas-title (&optional buffer)
  "The title of canvas BUFFER (default: the current one), its bar's and tab's.
When it shows a lone panel (see above), the panel's: the canvas doesn't
draw it over the panel; else the one an agent gave it (see A TITLE
GIVEN).  nil otherwise, and for a canvas with a name of its own (its
panel's top border says it)."
  (let ((buffer (or buffer (current-buffer))))
    (and (agent-ui--canvas-p buffer)
         (not (buffer-local-value 'agent-ui-canvas-name buffer))
         (or (with-current-buffer buffer (cdr (agent-ui--lone-panel)))
             (buffer-local-value 'agent-ui--given-title buffer)))))

(cl-defun agent-ui-set-title (title &key canvas)
  "Give CANVAS TITLE, for its bar and its tab to say (see A TITLE GIVEN).
TITLE nil or blank takes it back.  Its newlines spaces.  A canvas not
there yet is made, its pane opening with its first component.  An
error for a canvas with a name of its own (a project dashboard), or
shown in a section of another (`agent-ui-host': that section's
divider names it).  Returns the title it has now, or nil."
  (unless (or (null title) (stringp title))
    (agent-ui--fail "title: give a title, text (\"\" takes it away), not %s" (agent-ui--show-value title)))
  (when-let* ((hosted (agent-ui--hosted canvas)))
    (agent-ui--fail "canvas %s is shown in section %s of canvas %s: that section's divider names it"
                    canvas (nth 1 hosted) (buffer-local-value 'agent-ui--canvas-name (car hosted))))
  (let ((title (and title (string-trim (replace-regexp-in-string "[\n\r]+" " " title)))))
    (when (equal title "")
      (setq title nil))
    ;; Nothing to take back from a canvas not there.
    (when (or title (agent-ui--live-canvas-p canvas))
      (with-current-buffer (agent-ui--canvas-buffer canvas t)
        (when agent-ui-canvas-name
          (agent-ui--fail "canvas %s goes by its name, %s: it takes no title"
                          agent-ui--canvas-name agent-ui-canvas-name))
        (unless (equal title agent-ui--given-title)
          (setq agent-ui--given-title title)
          (agent-ui--run-hook agent-ui--title-changed-handlers 'agent-ui-title-changed-hook)
          (force-mode-line-update t))))
    title))

(defun agent-ui--title-cleared ()
  "The current canvas cleared: the title given it taken back with its components."
  (when agent-ui--given-title
    (setq agent-ui--given-title nil)
    (agent-ui--run-hook agent-ui--title-changed-handlers 'agent-ui-title-changed-hook)
    (force-mode-line-update t)))


(defun agent-ui-canvas-label (buffer)
  "What names canvas BUFFER where its name would (a tab): \"Agent UI:
NAME\" for a canvas with a name of its own (a project dashboard), \"Agent UI:
TITLE\" for its title (`agent-ui-canvas-title': its lone panel's, or the
one given it), nil otherwise."
  (when-let* ((name (and (agent-ui--canvas-p buffer)
                         (or (buffer-local-value 'agent-ui-canvas-name buffer)
                             (agent-ui-canvas-title buffer)))))
    (agent-ui-canvas-buffer-name name)))

(defun agent-ui--untitled-p (entry)
  "Whether ENTRY is its canvas's lone panel, its title not drawn (see above).
Not in a canvas with a name of its own: drawn as any panel's there."
  (and (not agent-ui-canvas-name)
       (equal (agent-ui--entry-id entry) (car (agent-ui--lone-panel)))))

(defun agent-ui--entry-context (entry ctx)
  "CTX for drawing ENTRY: its title left out if it's the lone panel (see above)."
  (if (agent-ui--untitled-p entry)
      (plist-put (copy-sequence ctx) :untitled t)
    ctx))

(defun agent-ui--check-untitled ()
  "In a canvas, after its components changed.
Its lone panel come, gone or retitled (see above), it drawn again, with
its title or without; its view's bar and its tab told
\(`agent-ui-title-changed-hook')."
  (when (derived-mode-p 'agent-ui-canvas-mode)
    (let ((lone (agent-ui--lone-panel)))
      (unless (equal lone agent-ui--untitled)
        (let ((ids (seq-filter (lambda (id) (and id (gethash id agent-ui--entries)))
                               (delete-dups (list (car agent-ui--untitled) (car lone))))))
          (setq agent-ui--untitled lone)
          (when ids (agent-ui--dirty ids))
          (agent-ui--run-hook agent-ui--title-changed-handlers 'agent-ui-title-changed-hook)
          (force-mode-line-update t))))))


(defun agent-ui--draw (entry ctx)
  "Draw ENTRY again at CTX's width, in its place.
Point and the windows' inside it kept at their line and column (its
text replaced, they went to its start).  In its canvas, whatever buffer
is current (another's text replaced by it, else)."
  (with-current-buffer (marker-buffer (agent-ui--entry-start entry))
    (agent-ui--draw-here entry ctx)))

(defun agent-ui--draw-here (entry ctx)
  "Draw ENTRY again (see `agent-ui--draw') for CTX, in the current canvas.
ENTRY is its own.  Otherwise than as an animation's frame (it changed):
what's drawn the same as last time (a panel's children that didn't
change) taken from its last drawing's memo, the rest drawn anew, into a
memo of its own (what wasn't taken gone); its lines that changed alone
put in its place.  Every child was drawn again (a panel of 21: 15-22 ms
and 7 MB each change; code fontified, tables measured)."
  (if agent-ui--memo
      (agent-ui--draw-here-1 entry ctx)
    (let* ((before (agent-ui--entry-memo entry))
           (agent-ui--memo-before before)
           (agent-ui--memo (setf (agent-ui--entry-memo entry) (make-hash-table :test #'equal))))
      ;; Its last drawing as it is in the buffer: its lines compared.
      (when before
        (dolist (key '(:text :starts :sizes))
          (when-let* ((value (gethash key before)))
            (puthash key value agent-ui--memo))))
      (agent-ui--draw-here-1 entry ctx))))

(defun agent-ui--draw-here-1 (entry ctx)
  "Draw ENTRY again for CTX, in its memo (`agent-ui--draw-here')."
  (agent-ui--drawn-at ctx entry)
  (let* ((inhibit-read-only t)
         (ctx (agent-ui--entry-context entry ctx))
         (start (agent-ui--entry-start entry))
         (end (agent-ui--entry-end entry))
         (footer (agent-ui--run-hook-until-success agent-ui--footer-handlers 'agent-ui-footer-functions (agent-ui--entry-id entry)
                                                   (plist-get ctx :width)))
         ;; Its id in the context: a component's buttons may change it (a choice).
         (text (agent-ui--joined nil
                                 (agent-ui-render (agent-ui--entry-component entry)
                                                  (plist-put (copy-sequence ctx) :id (agent-ui--entry-id entry)))
                                 (when footer (concat "\n" footer)))))
    ;; Only its lines that changed (a spinner's, a child's), the others
    ;; left as they are.
    (unless (and agent-ui--memo (agent-ui--splice entry text))
      (let ((places (agent-ui--places-in start end)))
        (save-excursion
          (agent-ui--replacing start end)
          (delete-region start end)
          (goto-char start)
          (insert (agent-ui--even text))
          (agent-ui--inserted start (point) (agent-ui--entry-id entry))
          ;; The end follows what's inserted at it; the start stays before it.
          (set-marker end (point)))
        (when places
          (agent-ui--restore-places places start end)))
      (when agent-ui--memo
        (agent-ui--splice-kept entry text)))
    (setf (agent-ui--entry-drawn entry)
          (list (agent-ui--entry-component entry) (plist-get ctx :width) (plist-get ctx :graphic) (and footer t)
                (plist-get ctx :untitled)))))

(defun agent-ui--inserted (start end id)
  "The drawing just inserted from START to END made component ID's.
Its id on it; its lines' marks (`agent-ui-same') left in the drawing,
not the buffer: they're for comparing it with the next frame's."
  (put-text-property start end 'agent-ui-id id)
  (remove-list-of-text-properties start end '(agent-ui-same)))

;; IMAGES REPLACED
;; Emacs keeps each image it renders in its cache, until it's gone unseen for
;; `image-cache-eviction-delay' (300 s): a component drawn again with another
;; image (an animation's frame, a source's update) left the one it replaced
;; there, an animated one seconds' worth of them (a panel's row of a
;; spinner and a graph: 4 GB, then Emacs froze 13 s clearing them).  So the
;; images canvases replace are flushed from the cache, once shown in none.
;; But flushing one garbages its frame (all of its windows drawn again,
;; Bug#6426), and one that comes back is rendered anew: a bar without an
;; end has its block's places again and again, a countdown and a timeline
;; a new image each second.  Flushed every 2 s, the frame was drawn whole
;; every 2 s, the bar's block rendered again each time round.  They're
;; flushed together, once a minute, those replaced over a minute ago (an
;; animation's frames repeating within it stay in the cache); and all at
;; once when the cache has grown by `agent-ui--image-flush-bytes' (big
;; images made fast, as that panel's were).

(defconst agent-ui--image-flush-check 2
  "Seconds between checks of the images canvases replaced, while there are.")

(defconst agent-ui--image-flush-interval 60
  "Seconds between flushes of replaced images, the image cache not growing.
Those flushed then were replaced this long ago, at least.")

(defconst agent-ui--image-flush-bytes (* 64 1024 1024)
  "Bytes the image cache grows by that flush the replaced images at once.")

(defvar agent-ui--images-replaced (make-hash-table :test #'equal)
  "Images canvases replaced, not flushed yet: spec -> when last replaced.")

(defvar agent-ui--images-timer nil
  "The timer of the next check of the images replaced, while there are.")

(defvar agent-ui--images-flushed nil
  "When replaced images were last flushed, the image cache's least size since.
\(TIME . BYTES): the cache grown by `agent-ui--image-flush-bytes' from BYTES
flushes them at once.")

(defun agent-ui--display-image (display)
  "The image a DISPLAY property shows: its spec, or nil.
DISPLAY is (image ...), or display specs with one: a slice's
\((slice ...) (image ...))."
  (cond ((eq (car-safe display) 'image) display)
        ((proper-list-p display) (seq-find (lambda (spec) (eq (car-safe spec) 'image)) display))))

(defun agent-ui--images-in (start end)
  "The images shown from START to END of the current buffer: their specs."
  (let ((pos start) (images nil))
    (while (< pos end)
      (when-let* ((image (agent-ui--display-image (get-text-property pos 'display))))
        (push image images))
      (setq pos (next-single-property-change pos 'display nil end)))
    images))

(defun agent-ui--images-shown ()
  "The images shown in the canvases: a table of their specs."
  (let ((shown (make-hash-table :test #'equal)))
    (dolist (canvas (agent-ui-canvases))
      (with-current-buffer canvas
        (save-restriction
          (widen)
          (dolist (image (agent-ui--images-in (point-min) (point-max)))
            (puthash image t shown)))))
    shown))

(defun agent-ui--replacing (start end)
  "The current canvas's text from START to END about to go: its images kept.
Flushed from Emacs's image cache with the others canvases replaced, when
it's time and they're shown in none (`agent-ui--images-check').  One
replaced again (an animation's frame coming back) is kept anew."
  (when-let* (((fboundp 'image-flush))
              (images (agent-ui--images-in start end)))
    (let ((now (funcall agent-ui-clock)))
      (dolist (image images)
        (puthash image now agent-ui--images-replaced)))
    (unless (timerp agent-ui--images-timer)
      ;; None kept until now: the cache's growth counted from here.
      (setq agent-ui--images-flushed (cons (car agent-ui--images-flushed) (image-cache-size))
            agent-ui--images-timer
            (run-with-timer agent-ui--image-flush-check nil #'agent-ui--images-check)))))

(defun agent-ui--images-check ()
  "Flush from Emacs's image cache the images canvases replaced, when it's time.
Checked every `agent-ui--image-flush-check' seconds while there are some.
The cache grown by `agent-ui--image-flush-bytes' since the last flush: all
of them.  Else, `agent-ui--image-flush-interval' after the last flush,
those replaced that long ago: an animation's frames repeating sooner (a
bar's block) stay in the cache.  Never one shown in a canvas (an image
`equal' to one shown is the same to the cache): it's no longer kept."
  (setq agent-ui--images-timer nil)
  (let* ((now (funcall agent-ui-clock))
         (size (image-cache-size))
         (least (min size (or (cdr agent-ui--images-flushed) size)))
         (grown (>= (- size least) agent-ui--image-flush-bytes))
         (old (- now agent-ui--image-flush-interval))
         (last (car agent-ui--images-flushed))
         (images (when (or grown (not last) (<= last old))
                   (cl-loop for image being the hash-keys of agent-ui--images-replaced
                            using (hash-values replaced)
                            when (or grown (<= replaced old)) collect image))))
    (setq agent-ui--images-flushed (cons last least))
    (when images
      (let ((shown (agent-ui--images-shown)))
        (dolist (image images)
          (remhash image agent-ui--images-replaced)
          (unless (gethash image shown)
            (with-demoted-errors "Agent UI: flushing a replaced image: %S"
              (image-flush image t)))))
      (setq agent-ui--images-flushed (cons now (image-cache-size))))
    (unless (zerop (hash-table-count agent-ui--images-replaced))
      (setq agent-ui--images-timer
            (run-with-timer agent-ui--image-flush-check nil #'agent-ui--images-check)))))

(defun agent-ui--line-starts (text)
  "Where TEXT's lines start, and one past its end: a vector, from 0."
  (let ((starts (list 0)) (pos 0))
    (while (setq pos (string-search "\n" text pos))
      (push (setq pos (1+ pos)) starts))
    (push (1+ (length text)) starts)
    (vconcat (nreverse starts))))

(defun agent-ui-same (line)
  "LINE, a copy, marked as drawn the same from frame to frame.
For a part of an animated component's drawing that reuses a line it drew
in its last frame (a panel's still child's): marked once, as it's first
drawn, and reused as it is, the frame that draws it again leaves it as it
is without comparing it (`agent-ui--same-text-p'), a big table's 300 lines
compared each frame (3 ms) not.  Its mark, `agent-ui-same', on its first
and last characters (over it all, the panel's whole text took five times
as long to join); an empty line isn't marked."
  (let ((line (copy-sequence line))
        (mark (list 'same)))
    (when (> (length line) 0)
      (put-text-property 0 1 'agent-ui-same mark line)
      (put-text-property (1- (length line)) (length line) 'agent-ui-same mark line))
    line))

(defun agent-ui--same-mark-p (a from-a to-a b from-b to-b)
  "Whether A's line FROM-A..TO-A and B's FROM-B..TO-B are marked the same.
As long, the same mark of `agent-ui-same' on the first and last
characters of each: the same line, drawn again (a line made of a marked
one and another isn't marked at both ends)."
  (when-let* (((> to-a from-a))
              (mark (get-text-property from-a 'agent-ui-same a)))
    (and (= (- to-a from-a) (- to-b from-b))
         (eq mark (get-text-property (1- to-a) 'agent-ui-same a))
         (eq mark (get-text-property from-b 'agent-ui-same b))
         (eq mark (get-text-property (1- to-b) 'agent-ui-same b)))))

(defun agent-ui--same-text-p (a from-a to-a b from-b to-b)
  "Whether A from FROM-A to TO-A is B from FROM-B to TO-B, faces and all.
Marked the same (`agent-ui-same'); else its characters, then its
properties, compared in place: nothing copied.  Nil also where they're
the same, cut in other places (drawn again)."
  (or (agent-ui--same-mark-p a from-a to-a b from-b to-b)
      (agent-ui--same-chars-p a from-a to-a b from-b to-b)))

(defun agent-ui--same-chars-p (a from-a to-a b from-b to-b)
  "Whether A from FROM-A to TO-A is B from FROM-B to TO-B, compared in place.
Its characters, then its properties (`agent-ui--same-text-p')."
  (and (= (- to-a from-a) (- to-b from-b))
       (eq t (compare-strings a from-a to-a b from-b to-b))
       (let ((i from-a) (j from-b) (same t))
         (while (and same (< i to-a))
           (let ((next-a (next-property-change i a to-a))
                 (next-b (next-property-change j b to-b)))
             (setq same (and (= (- next-a i) (- next-b j))
                             (equal (text-properties-at i a) (text-properties-at j b)))
                   i next-a
                   j next-b)))
         same)))

(defun agent-ui--splice-kept (entry text)
  "Keep ENTRY's TEXT, as just drawn whole, for its next frame's splice.
TEXT, where its lines start, and how long each is in the buffer (evened in
the GUI: a line's length may change), in its memo (`agent-ui--splice')."
  (let ((sizes nil))
    (save-excursion
      (goto-char (agent-ui--entry-start entry))
      (let ((end (agent-ui--entry-end entry)))
        (while (progn (push (- (min (line-end-position) end) (point)) sizes)
                      (and (< (line-end-position) end)
                           (zerop (forward-line 1)))))))
    (puthash :text text agent-ui--memo)
    (puthash :starts (agent-ui--line-starts text) agent-ui--memo)
    (puthash :sizes (vconcat (nreverse sizes)) agent-ui--memo)))

(defun agent-ui--splice (entry text)
  "Put ENTRY's TEXT in place of its last frame's, its changed lines alone.
In an animation's frame (`agent-ui--memo'): its lines compared in place
with the last frame's, each changed one evened and put in its place; the
others left as they are, not copied, evened and inserted again (a big
panel's whole text, every frame, beside a spinner: garbage collected for
120 ms every second).  Nil if it can't (no last frame kept, its lines
more or fewer, its text changed since): then it's drawn whole."
  (let* ((old (gethash :text agent-ui--memo))
         (old-starts (gethash :starts agent-ui--memo))
         (sizes (gethash :sizes agent-ui--memo))
         (start (agent-ui--entry-start entry))
         (end (agent-ui--entry-end entry))
         (starts (and old (agent-ui--line-starts text)))
         (n (1- (length starts))))
    (when (and starts
               (= (length starts) (length old-starts))
               (= n (length sizes))
               (= (- end start) (+ (cl-reduce #'+ sizes) (1- n))))
      (let ((pos (marker-position start))
            (id (agent-ui--entry-id entry)))
        (dotimes (i n)
          (let ((size (aref sizes i))
                (from (aref starts i))
                (to (1- (aref starts (1+ i)))))
            (unless (agent-ui--same-text-p text from to old (aref old-starts i) (1- (aref old-starts (1+ i))))
              (let ((places (agent-ui--places-in pos (+ pos size)))
                    (line (agent-ui--even (substring text from to))))
                (save-excursion
                  (goto-char pos)
                  (agent-ui--replacing pos (+ pos size))
                  (delete-region pos (+ pos size))
                  (insert line)
                  (agent-ui--inserted pos (point) id))
                (setq size (length line))
                (aset sizes i size)
                (when places
                  (agent-ui--restore-places places pos (+ pos size)))))
            (setq pos (+ pos size 1))))
        ;; Its end after its last line, whatever was inserted at it.
        (set-marker end (1- pos))
        (puthash :text text agent-ui--memo)
        (puthash :starts starts agent-ui--memo)
        t))))

(defun agent-ui--edit (entry edits &optional head tail)
  "EDITS (see `agent-ui-define''s :extend) done on ENTRY's drawing.
In its place: its lines from its type's drawing's first, under HEAD lines (its
title's), its end above TAIL lines (its actions')."
  ;; Drawn otherwise than as an animation's frame: its frames' drawings
  ;; drawn anew.
  (setf (agent-ui--entry-memo entry) nil)
  (let ((head (or head 0))
        (tail (or tail 0))
        (inhibit-read-only t)
        (id (agent-ui--entry-id entry))
        (places (agent-ui--places-in (agent-ui--entry-start entry) (agent-ui--entry-end entry))))
    (save-excursion
      (save-restriction
        (narrow-to-region (agent-ui--entry-start entry) (agent-ui--entry-end entry))
        (dolist (edit edits)
          (pcase edit
            (`(replace ,line ,text)
             (goto-char (point-min))
             (forward-line (+ head line))
             (agent-ui--replacing (point) (line-end-position))
             (delete-region (point) (line-end-position))
             (insert (propertize (agent-ui--even text) 'agent-ui-id id)))
            (`(delete ,line ,count)
             (goto-char (point-min))
             (forward-line (+ head line))
             (agent-ui--replacing (point) (save-excursion (forward-line count) (point)))
             (delete-region (point) (progn (forward-line count) (point))))
            (`(insert ,before-end ,text)
             (goto-char (point-max))
             (setq before-end (+ before-end tail))
             (if (= before-end 0)
                 (insert (propertize (concat "\n" (agent-ui--even text)) 'agent-ui-id id))
               (forward-line (- 1 before-end))
               (beginning-of-line)
               (insert (propertize (concat (agent-ui--even text) "\n") 'agent-ui-id id))))
            (_ (error "Not an edit: %S" edit))))
        (set-marker (agent-ui--entry-end entry) (point-max))))
    (when places
      (agent-ui--restore-places places (agent-ui--entry-start entry) (agent-ui--entry-end entry)))))

(defun agent-ui--extend (entry ctx)
  "ENTRY drawn again by editing its drawing (its type's :extend), for CTX.
From the component it was drawn as: an append draws only what's appended
\(a long log was drawn again whole, each line).  Non-nil if so; nil if
its type can't (then it's drawn whole)."
  (let* ((drawn (agent-ui--entry-drawn entry))
         (old (car drawn))
         (new (agent-ui--entry-component entry))
         (ctx (agent-ui--entry-context entry ctx))
         ;; Drawn at this width, for this kind of frame, no line under it
         ;; then or now, its title drawn then as now: else drawn whole.
         (type (and old (not (eq old new))
                    (equal (cdr drawn) (list (plist-get ctx :width) (plist-get ctx :graphic) nil
                                             (plist-get ctx :untitled)))
                    ;; Its title and actions as they were: the lines around
                    ;; its drawing the same.
                    (equal (plist-get old :title) (plist-get new :title))
                    (equal (plist-get old :caption) (plist-get new :caption))
                    (equal (plist-get old :actions) (plist-get new :actions))
                    (not (agent-ui--run-hook-until-success agent-ui--footer-handlers 'agent-ui-footer-functions (agent-ui--entry-id entry)
                                                           (plist-get ctx :width)))
                    (equal (plist-get old :type) (plist-get new :type))
                    (ignore-error agent-ui-error (agent-ui-type (plist-get new :type)))))
         (extend (and type (agent-ui-type-extend type)))
         (edits (and extend
                     ;; Wrong (`agent-ui-error'): drawn whole, which says
                     ;; so.  Its :extend failing (a bug, maybe an agent's
                     ;; type's): said, and drawn whole.
                     (with-demoted-errors "Agent UI: drawing only what changed failed, drawn whole: %S"
                       (ignore-error agent-ui-error
                         (funcall extend (agent-ui-check type old) (agent-ui-check type new)
                                  (plist-put (copy-sequence ctx) :id (agent-ui--entry-id entry)))))))
         ;; Cut already, or past the cap (`agent-ui-max-chars') once edited:
         ;; drawn whole, cut where it should be (a table's rows appended went
         ;; after its "… N characters more", the rows between them gone).
         ;; Cut already is asked of its drawing, not of its size: cut at a
         ;; line's end, it can be a long line under the cap.
         (edits (and edits
                     (not (text-property-any (agent-ui--entry-start entry) (agent-ui--entry-end entry)
                                             'agent-ui-cut t))
                     (or (agent-ui-type-whole type)
                         (<= (+ (- (agent-ui--entry-end entry) (agent-ui--entry-start entry))
                                (cl-loop for edit in edits
                                         sum (pcase edit
                                               (`(,(or 'insert 'replace) ,_ ,text) (1+ (length text)))
                                               (_ 0))))
                             agent-ui-max-chars))
                     edits)))
    (when edits
      ;; Its drawing's lines counted from its own first, under its title's
      ;; (they were the entry's: a titled log's counts went over its title),
      ;; its end before its actions' (lines appended went under them).
      (agent-ui--edit entry edits
                      (cl-count ?\n (or (agent-ui--title-text new ctx) ""))
                      (cl-count ?\n (or (agent-ui--under-text
                                         new (plist-put (copy-sequence ctx) :id (agent-ui--entry-id entry)))
                                        "")))
      (setf (car (agent-ui--entry-drawn entry)) new)
      t)))

(defun agent-ui--flush-before-press ()
  "In a canvas, draw its dirty components.
That's before a button's action is looked up
\(`agent-ui-before-press-hook')."
  (when (derived-mode-p 'agent-ui-canvas-mode)
    (agent-ui--flush)))


(defun agent-ui--flush ()
  "Redraw the current canvas's dirty components."
  (when (timerp agent-ui--redraw-timer)
    (cancel-timer agent-ui--redraw-timer))
  (setq agent-ui--redraw-timer nil)
  (when (or agent-ui--dirty agent-ui--dirty-sections)
    (let* ((ctx (agent-ui--context))
           ;; Drawn at another width before (at once, out of a window), or
           ;; for other cells (the GUI's, now in a terminal): all of it
           ;; drawn now.
           (all (or (and agent-ui--width (not (equal agent-ui--width (plist-get ctx :width))))
                    (and agent-ui--cell (not (equal agent-ui--cell (agent-ui--cell-size ctx))))))
           (dirty (if all agent-ui--order agent-ui--dirty))
           (sections (if all (mapcar #'agent-ui--section-name agent-ui--sections) agent-ui--dirty-sections)))
      (setq agent-ui--dirty nil
            agent-ui--dirty-sections nil
            agent-ui--width (plist-get ctx :width)
            agent-ui--cell (agent-ui--cell-size ctx))
      (dolist (id agent-ui--order)
        (when (member id dirty)
          (let ((entry (gethash id agent-ui--entries)))
            (or (agent-ui--extend entry ctx)
                (agent-ui--draw entry ctx)))))
      (dolist (section agent-ui--sections)
        (when (member (agent-ui--section-name section) sections)
          (agent-ui--draw-section section ctx)))
      (agent-ui--fold-refresh)))
  (agent-ui--animate))

(defun agent-ui--dirty (ids)
  "Redraw IDS of the current canvas `agent-ui-redraw-delay' from now.
With any others by then.  While its window is being resized, once its
size settles (`agent-ui--size-changed'): drawn before, all of it was
drawn at a width it only went through."
  (dolist (id ids)
    (cl-pushnew id agent-ui--dirty :test #'equal))
  (unless (or agent-ui--redraw-timer agent-ui--resize-timer)
    (let ((buffer (current-buffer)))
      (setq agent-ui--redraw-timer
            (run-with-timer agent-ui-redraw-delay nil
                            (lambda ()
                              (when (buffer-live-p buffer)
                                (with-current-buffer buffer
                                  (agent-ui--flush)))))))))

(defun agent-ui-canvas-redraw (&optional canvas)
  "Redraw every component of CANVAS (default: the current buffer's) now."
  (interactive)
  (agent-ui--in (or canvas (current-buffer))
    (agent-ui--show-if-hidden)
    ;; Drawn anew, nothing as last drawn: a file it reads, the theme's
    ;; colours may have changed.
    (maphash (lambda (_ entry) (setf (agent-ui--entry-memo entry) nil)) agent-ui--entries)
    (agent-ui--dirty-all)
    (agent-ui--flush)))

(defun agent-ui--dirty-all (&optional but)
  "Every component and divider of the current canvas redrawn soon.
But BUT, an entry or a section drawn now, unless it's to be already."
  (setq agent-ui--dirty-sections
        (seq-union agent-ui--dirty-sections
                   (mapcar #'agent-ui--section-name (remq but agent-ui--sections))))
  (agent-ui--dirty (seq-remove (lambda (id) (eq (gethash id agent-ui--entries) but)) agent-ui--order)))

(defun agent-ui--redraw-anew (entry)
  "Redraw ENTRY of the current canvas soon, nothing of it as last drawn.
For what its drawing says besides its component (its canvas's buttons
held or not): its plist unchanged, a panel drawn again took a child from
its memo, and an append edited its drawing in place."
  (setf (agent-ui--entry-memo entry) nil
        (agent-ui--entry-drawn entry) nil)
  (agent-ui--dirty (list (agent-ui--entry-id entry))))

(defun agent-ui--redraw-showing (shows-p)
  "Redraw soon the components SHOWS-P holds for, in every canvas.
SHOWS-P is called with a component, then with those inside it (a
panel's children, a compare's options', theirs, a step's body as a
markdown component, its steps' too): holding for any, the canvas's
component is marked dirty, its last drawing's memo forgotten.
For what's ready after it was drawn (an image downloaded, a diagram
drawn, a formula typeset): its plist unchanged, a panel drawn again
took such a child from its memo (`agent-ui-memo'), as it was then
\(\"drawing…\").
  (agent-ui--redraw-showing
   (lambda (c) (equal (plist-get c :url) \"https://x/a.png\")))"
  (cl-labels ((shows (component)
                (and (agent-ui--plist-p component)
                     (or (funcall shows-p component)
                         (cl-loop for child in (plist-get component :children)
                                  thereis (shows child))
                         (cl-loop for option in (plist-get component :options)
                                  thereis (and (agent-ui--plist-p option)
                                               (shows (plist-get option :component))))
                         (steps-show (plist-get component :steps)))))
              ;; A step's body is Markdown, not a component: drawn as a
              ;; markdown one (`agent-ui-steps--body'), a diagram in it too.
              (steps-show (steps)
                (cl-loop for step in steps
                         thereis (and (agent-ui--plist-p step)
                                      (or (and (stringp (plist-get step :body))
                                               (funcall shows-p (list :type "markdown"
                                                                      :markdown (plist-get step :body))))
                                          (steps-show (plist-get step :steps)))))))
    (dolist (canvas (agent-ui-canvases))
      (with-current-buffer canvas
        (cl-loop for id in agent-ui--order
                 for entry = (gethash id agent-ui--entries)
                 when (shows (agent-ui--entry-component entry))
                 do (agent-ui--redraw-anew entry))))))

(defun agent-ui--cell-size (ctx)
  "CTX's character cell: (WIDTH HEIGHT) in pixels."
  (list (plist-get ctx :char-width) (plist-get ctx :line-height)))

(defvar agent-ui--resize-delay 0.25
  "Seconds a canvas's window keeps its size before it's drawn for it.
See `agent-ui--size-changed'.  Longer than `agent-ui-pane-resize-delay': a
session's views are drawn for their widths as its pane is planned again
\(`agent-ui--pane-view-lines'), not once before that too.")

(defun agent-ui--resized-p ()
  "Non-nil if the current canvas isn't drawn for its window as it is now.
Drawn at another width, or for other cells; never for an empty one."
  (let ((ctx (agent-ui--context)))
    (and (or agent-ui--order agent-ui--sections)
         (not (and (equal agent-ui--width (plist-get ctx :width))
                   (equal agent-ui--cell (agent-ui--cell-size ctx)))))))

(defun agent-ui--size-check (window)
  "WINDOW's canvas drawn again soon if not drawn for its window as it is.
Its components at the new width, for the new cells."
  (with-current-buffer (window-buffer window)
    (when (agent-ui--resized-p)
      (agent-ui--dirty-all))))

(defun agent-ui--size-changed (window)
  "WINDOW's size changed, or its font's: its canvas drawn for it once settled.
That's `agent-ui--resize-delay' after its last change, if it isn't drawn
for its window as it is then: a border dragged, once it's let go.  At
each width it went through, all of it was drawn (every chart's SVG made
again, an html card's file read again), the delay between redraws alone
keeping them apart.  Its updates meanwhile drawn then too, with the rest."
  (with-current-buffer (window-buffer window)
    (when (or agent-ui--resize-timer (agent-ui--resized-p))
      (when (timerp agent-ui--resize-timer)
        (cancel-timer agent-ui--resize-timer))
      (when (timerp agent-ui--redraw-timer)
        (cancel-timer agent-ui--redraw-timer))
      (setq agent-ui--redraw-timer nil
            agent-ui--resize-timer (run-with-timer agent-ui--resize-delay nil
                                                   #'agent-ui--size-settled (current-buffer))))))

(defconst agent-ui--resized-handlers '(agent-ui--pane-changed-h)
  "Agent UI's own, called in a canvas drawn again for its window's new size:
its pane fitted to it (agent-ui-pane.el), its views as high as they're
drawn now.  Its pane measured them while their old drawing showed.")

(defun agent-ui--size-settled (canvas)
  "CANVAS's window kept its size: CANVAS drawn for it now, its updates too.
Called by its timer (`agent-ui--size-changed'), or at once by its pane
planning its views (`agent-ui--pane-view-lines')."
  (when (buffer-live-p canvas)
    (with-current-buffer canvas
      (when (timerp agent-ui--resize-timer)
        (cancel-timer agent-ui--resize-timer))
      (setq agent-ui--resize-timer nil)
      (let ((resized (agent-ui--resized-p)))
        (when resized
          (agent-ui--dirty-all))
        (when (or agent-ui--dirty agent-ui--dirty-sections)
          (agent-ui--flush))
        (when resized
          (dolist (handler agent-ui--resized-handlers)
            (when (fboundp handler)
              (agent-ui--call-alone handler nil))))))))

(defun agent-ui--text-scaled ()
  "The canvas's text scaled (C-x C-+, C-x C--).
Its components drawn again for its new width and cells (no window's size
changed: they stayed drawn for the old ones until g r)."
  (dolist (window (get-buffer-window-list (current-buffer) nil t))
    (agent-ui--size-check window)))

(defun agent-ui--font-changed ()
  "A frame's font changed.
Its size: `text-scale-adjust' aside, `set-frame-font'.  The canvases
drawn again, for their new cells.  Their windows' size in pixels stays:
`window-size-change-functions' doesn't say."
  (dolist (buffer (agent-ui-canvases))
    (with-current-buffer buffer
      (when (or agent-ui--order agent-ui--sections)
        (agent-ui--dirty-all)))))

;; In `after-setting-font-hook', by `agent-ui-mode' (agent-ui.el).

;; ====== ANIMATION ======
;; One clock for every canvas: a timer whose tick draws the frame of each
;; animated canvas due, then has Emacs show them all in one redisplay.
;; Each canvas had a timer of its own, each at its own time, each forcing
;; its own redisplay: with a session's canvas, an ask canvas and a run's
;; animated at once, three redisplays a tick, each one's timed share of
;; its cost counting whatever else was waiting to be shown.

(defvar agent-ui--clock nil
  "The animation clock: a timer drawing the frames of the canvases animated.
See `agent-ui--clock-tick'.")

(defvar agent-ui--animating nil
  "The canvases animated: those with an `agent-ui--animation-due'.")

(defconst agent-ui--unseen-wait 1.0
  "Seconds between looks at a canvas animated only where it isn't seen.
In windows of frames iconified or invisible: no hook says when they're
shown again (see WHERE IT'S SEEN).")

(defun agent-ui--animated-ids ()
  "The ids of the current canvas's animated components, in order."
  (seq-filter (lambda (id)
                (agent-ui-animated-p (agent-ui--entry-component (gethash id agent-ui--entries))))
              agent-ui--order))

(defun agent-ui--running-sections ()
  "The current canvas's sections running: their mark glows.
Those with a divider: one with none (PLAIN) shows no mark to glow."
  (seq-filter (lambda (section) (and (eq (agent-ui--section-state section) 'running)
                                     (not (agent-ui--section-plain section))))
              agent-ui--sections))

(defun agent-ui--animate ()
  "Animate the current canvas if a component is animated, or a section runs.
Its frame at the clock's next tick, though it waited for a later one (a
countdown's next minute): what changed is shown (a spinner).  Not
animated if none is.  Its animated components kept (`agent-ui--animated'):
its frames look at them alone."
  (setq agent-ui--animated (agent-ui--animated-ids))
  (if (or agent-ui--animated (agent-ui--running-sections))
      (agent-ui--animate-at 0)
    (agent-ui--stop-animation)))

(defun agent-ui--animate-at (due)
  "The current canvas's next animation frame at DUE, a `float-time'.
0: at the clock's next tick, then at each, until a frame puts its next
one later (`agent-ui--frame-next').  The clock set for it."
  (setq agent-ui--animation-due due)
  (unless (memq (current-buffer) agent-ui--animating)
    (push (current-buffer) agent-ui--animating))
  (agent-ui--clock-next))

(defun agent-ui--stop-animation ()
  "Stop the current canvas's animation: no frame of it at the clock's ticks.
The clock stopped with the last canvas animated."
  (setq agent-ui--animation-due nil
        agent-ui--animating (delq (current-buffer) agent-ui--animating))
  (agent-ui--clock-next))

(defun agent-ui--clock-next ()
  "Set the animation clock for the frame of the canvas animated due first.
A tick each `agent-ui-animation-interval' while one is due within one;
else none until the first is due (a countdown an hour past its end: its
next minute), then each interval again.  Stopped when none is animated."
  (setq agent-ui--animating (seq-filter (lambda (canvas)
                                          (and (buffer-live-p canvas)
                                               (buffer-local-value 'agent-ui--animation-due canvas)))
                                        agent-ui--animating))
  (if (not agent-ui--animating)
      (agent-ui--clock-in nil)
    (let ((soonest (- (seq-min (mapcar (lambda (canvas) (buffer-local-value 'agent-ui--animation-due canvas))
                                       agent-ui--animating))
                      (float-time))))
      (cond ((> soonest agent-ui-animation-interval)
             (agent-ui--clock-in soonest))
            ;; Ticking each interval already: its frame at the next.
            ((not (and (memq agent-ui--clock timer-list)
                       (<= (- (timer-until agent-ui--clock nil)) agent-ui-animation-interval)))
             (agent-ui--clock-in agent-ui-animation-interval))))))

(defun agent-ui--clock-in (seconds)
  "The animation clock's next tick in SECONDS, then each interval.
SECONDS nil: the clock stopped."
  (when (timerp agent-ui--clock)
    (cancel-timer agent-ui--clock))
  (setq agent-ui--clock (and seconds (run-with-timer seconds agent-ui-animation-interval
                                                     #'agent-ui--clock-tick))))

(defun agent-ui--clock-tick ()
  "The animation clock's tick: a frame of each canvas animated due by now.
Drawn and shown together (`agent-ui--frame')."
  ;; A millisecond's slack: the clock set for a canvas's later frame may
  ;; come a hair before it, its time rounded.
  (let ((now (+ (float-time) 0.001)))
    (apply #'agent-ui--frame
           (seq-filter (lambda (canvas)
                         (when-let* (((buffer-live-p canvas))
                                     (due (buffer-local-value 'agent-ui--animation-due canvas)))
                           (<= due now)))
                       agent-ui--animating))))

(defun agent-ui--shown (window)
  "WINDOW shows the canvas now (its `window-buffer-change-functions').
The canvas is current: WINDOW showed it until now, or shows it now.
Its animation, stopped while it was in no window, started again.  The
canvas emptied and still empty, in WINDOW: WINDOW closes, as its panes
did then.  It wasn't live when the canvas emptied (another workspace's,
in a window configuration saved), its layout restored now.  Drawn for
another width or other cells than WINDOW's (never in a window yet: at
the default width), drawn for WINDOW's now, as it's shown, not
`agent-ui-redraw-delay' later: its old drawing showed first, its panels
then widening."
  (cond ((not (eq (window-buffer window) (current-buffer)))
         (agent-ui--animate))
        ((and agent-ui--emptied (agent-ui--empty-p))
         (agent-ui--close-empty-window window (current-buffer)))
        (t (agent-ui--size-check window)
           (agent-ui--flush))))

(defun agent-ui--entry-memo-table (entry)
  "ENTRY's memo for its animation's frames (`agent-ui--memo'), made if none."
  (or (agent-ui--entry-memo entry)
      (setf (agent-ui--entry-memo entry) (make-hash-table :test #'equal))))

(defvar agent-ui--framing nil
  "Non-nil while a frame is drawn (`agent-ui--frame').")

;; A FRAME IN A FRAME
;; Emacs's `redisplay' runs the timers due first, and a frame's redisplay
;; (`agent-ui--frame-shown') ran the animation clock's when it was behind
;; (a slow drawing, Emacs busy): its tick drew another frame inside the
;; first, the same canvases again, and that one's redisplay another.  A
;; frame isn't drawn inside another: the clock's next tick draws it.
(defun agent-ui--frame (&rest canvases)
  "The next frame of CANVASES' animated components, shown at once.
Each canvas's drawn (`agent-ui--frame-draw'), then all shown in one
redisplay, a slow component drawn less often (`agent-ui--frame-shown').
Each canvas's next frame when the next of its components is due
\(`agent-ui--frame-next'), the clock set for the first
\(`agent-ui--clock-next').  One whose frame fails is left out, the
others drawn.  Nothing while another frame is drawn (see A FRAME IN A
FRAME)."
  (unless agent-ui--framing
    (let* ((agent-ui--framing t)
           (frames (delq nil (mapcar (lambda (canvas)
                                       (with-demoted-errors "Agent UI: a canvas's animation frame failed: %S"
                                         (agent-ui--frame-draw canvas)))
                                     canvases))))
      (when-let* ((drawn (seq-mapcat (lambda (frame) (plist-get frame :drawn)) frames)))
        (agent-ui--frame-shown drawn (seq-some (lambda (frame) (plist-get frame :changed)) frames)))
      (dolist (frame frames)
        (when (buffer-live-p (plist-get frame :canvas))
          (with-current-buffer (plist-get frame :canvas)
            (agent-ui--frame-next (plist-get frame :ids) (plist-get frame :every) (plist-get frame :clock)))))
      (agent-ui--clock-next))))

(defun agent-ui--frame-draw (canvas)
  "Draw the next frame of CANVAS's animated components, where they're seen.
Those animated at its last change looked at alone (not every component
each frame), those whose drawing changes by now (`agent-ui-animated-wait':
a countdown's next second, a minute an hour past its end) and still
animated drawn again if they're seen (see WHERE IT'S SEEN: one folded
away or scrolled out of its windows waits for a frame where it is): their
parts drawn the same as time passes as last drawn (`agent-ui-memo'), one
drawn as the last frame drew it left as it is.  Its frame for
`agent-ui--frame' to show: a plist, its CANVAS, the :ids animated still,
whether a section's mark glows (:every frame), the :clock it was drawn
at (`agent-ui-clock'), what it :drawn for `agent-ui--frame-shown' and
whether that :changed the canvas.  nil if none is animated any more; in
no window, its animation stopped, started again once it's shown
\(`agent-ui--shown'); in windows of frames iconified or invisible alone,
nothing drawn, looked at again `agent-ui--unseen-wait' later."
  (when (buffer-live-p canvas)
    (with-current-buffer canvas
      (let ((ranges (agent-ui--seen-ranges)))
        (cond
         ((not (agent-ui--window))
          (ignore (agent-ui--stop-animation)))
         ((not ranges)
          (ignore (agent-ui--animate-at (+ (float-time) agent-ui--unseen-wait))))
         (t
          (let* ((clock (funcall agent-ui-clock))
                 (due nil)
                 (ids (setq agent-ui--animated
                            (seq-filter (lambda (id)
                                          (when-let* ((entry (gethash id agent-ui--entries))
                                                      (memo (agent-ui--entry-memo-table entry)))
                                            ;; Not due: animated still, as it is
                                            ;; till then.
                                            (or (agent-ui--frame-later-p memo clock)
                                                ;; Its check kept for its drawing.
                                                (when-let* ((wait (let ((agent-ui--memo memo))
                                                                    (agent-ui-animated-wait
                                                                     (agent-ui--entry-component entry)))))
                                                  ;; Not seen: animated still, drawn
                                                  ;; at a frame where it is.
                                                  (or (agent-ui--folded-p id)
                                                      (not (agent-ui--seen-p (agent-ui--entry-start entry)
                                                                             (agent-ui--entry-end entry) ranges))
                                                      (push (cons entry wait) due))))))
                                        agent-ui--animated)))
                 (sections (agent-ui--running-sections))
                 (glowing (seq-filter (lambda (section)
                                        (agent-ui--seen-p (agent-ui--section-start section)
                                                          (agent-ui--section-end section) ranges))
                                      sections)))
            (cond
             ((not (or ids sections))
              (ignore (agent-ui--animate)))
             ;; Nothing seen to draw: looked at again at its next frame.
             ((not (or due glowing))
              (list :canvas canvas :ids ids :every (and sections t) :clock clock))
             (t
              (cl-incf agent-ui--tick)
              (let ((ctx (agent-ui--context))
                    (modified (buffer-modified-tick))
                    (drawn nil))
                (pcase-dolist (`(,entry . ,wait) (nreverse due))
                  (let ((agent-ui--memo (agent-ui--entry-memo-table entry))
                        (now (float-time))
                        (collecting gc-elapsed))
                    (agent-ui--draw entry ctx)
                    ;; Its drawing as it is until then: at that very time, a
                    ;; time shown may still round to the one before.
                    (if (> wait 0)
                        (puthash :next (+ clock wait 0.01) agent-ui--memo)
                      (remhash :next agent-ui--memo))
                    ;; Its own time: a garbage collection that came in it
                    ;; (120 ms, every few seconds) left out, its animation
                    ;; held a second after each.
                    (push (list agent-ui--memo now (- (float-time) now (- gc-elapsed collecting))) drawn)))
                (dolist (section glowing)
                  (agent-ui--draw-section section ctx))
                (when glowing
                  (agent-ui--fold-refresh))
                (list :canvas canvas :ids ids :every (and sections t) :clock clock :drawn drawn
                      :changed (and drawn (/= modified (buffer-modified-tick))))))))))))))

(defun agent-ui--frame-later-p (memo clock)
  "Whether a component's next frame is later than now, by its MEMO.
Its drawing changing later than CLOCK (`agent-ui-clock'), or a slow one
drawn less often (`agent-ui-animation-share'); changed, drawn at once
\(its memo made anew)."
  (or (< clock (gethash :next memo 0))
      (< (float-time) (gethash :not-before memo 0))))

(defun agent-ui--frame-shown (drawn changed)
  "Show a frame's DRAWN components, each drawn less often if it costs.
DRAWN: (MEMO START TIME) each, its memo, when its drawing started, how
long it took, of every canvas drawn at the clock's tick.  CHANGED:
whether they changed their canvases.  Emacs's redisplay of them done
now, once for them all, as it would be once the frame's done, and timed:
it's their frame's cost too (Emacs drawing a canvas's window again, a
chart's slices beside a spinner: 15 ms where the spinner's drawing took
1).  None if they didn't change them (a countdown drawn the same: a
redisplay forced for nothing).  Each one's next frame then waits until
its drawing and that redisplay are `agent-ui-animation-share' of the
time since it started, a second at most."
  (let* ((start (float-time))
         (collecting gc-elapsed)
         (shown (if changed
                    (progn (redisplay) (- (float-time) start (- gc-elapsed collecting)))
                  0)))
    (pcase-dolist (`(,memo ,now ,took) drawn)
      (let ((wait (min 1.0 (/ (+ took shown) (max agent-ui-animation-share 0.01)))))
        (when (> wait agent-ui-animation-interval)
          (puthash :not-before (+ now wait) memo))))))

(defun agent-ui--frame-next (ids every clock)
  "The current canvas's next frame, when the first of IDS is due.
EVERY: one is drawn each frame (a running section's glow).  Each of IDS
due when its drawing changes (from CLOCK, `agent-ui-clock'), and not
before its slow frames allow: its frame due then when that's later than
the clock's next tick (a countdown an hour past its end: a minute, not
400 frames drawing it the same); else at the next tick."
  (let ((soonest (if every 0 most-positive-fixnum))
        (now (float-time)))
    (dolist (id ids)
      (when-let* ((entry (gethash id agent-ui--entries))
                  (memo (agent-ui--entry-memo-table entry)))
        (setq soonest (min soonest (max (- (gethash :next memo 0) clock)
                                        (- (gethash :not-before memo 0) now))))))
    (agent-ui--animate-at (if (> soonest agent-ui-animation-interval) (+ now soonest) 0))))

(defun agent-ui--stop-timers ()
  "Stop the current canvas's timers, and its components with them.
Its components go with it, panels' children too; the canvases its
sections hosted, on their own again."
  (dolist (id agent-ui--order)
    (agent-ui--run-hook agent-ui--removed-handlers 'agent-ui-removed-functions id)
    (agent-ui--children-stopped (agent-ui--entry-component (gethash id agent-ui--entries))
                                nil (agent-ui-key-section id)))
  (setq agent-ui--hosts (seq-remove (lambda (host) (eq (cadr host) (current-buffer))) agent-ui--hosts))
  (when (timerp agent-ui--redraw-timer)
    (cancel-timer agent-ui--redraw-timer))
  (when (timerp agent-ui--resize-timer)
    (cancel-timer agent-ui--resize-timer))
  (setq agent-ui--redraw-timer nil
        agent-ui--resize-timer nil)
  (agent-ui--stop-animation))

;; ====== COMPONENTS ======
;; Each component is kept by its key: its id, in a section SECTION/ID (see
;; SECTIONS below).  Looking one up by its id is done in the section
;; `agent-ui--in-section' says; by its key (a canvas's hooks, buttons and
;; timers get keys), in its own, whatever that says.

(defun agent-ui--key (id section)
  "The key of component ID in SECTION (a name; nil: the canvas's own).
ID, or SECTION/ID; ID itself if it's a key already (it has a /: an id
hasn't)."
  (if (or (null section) (not (stringp id)) (string-search "/" id))
      id
    (concat section "/" id)))

(defun agent-ui-key-section (key)
  "The section a component of key KEY is in: its name; nil for the canvas's own.
A key is what a canvas's answer function gets (`agent-ui-answer-function'):
SECTION/ID in a section, ID in the canvas's own."
  (when-let* ((at (and (stringp key) (string-search "/" key))))
    (substring key 0 at)))

(defun agent-ui-key-id (key)
  "The id of the component of key KEY."
  (if-let* ((at (and (stringp key) (string-search "/" key))))
      (substring key (1+ at))
    key))

(defun agent-ui--unkeyed (text section)
  "TEXT with the keys of SECTION's components in it as their ids.
They're SECTION/ID: an answer's \"Answer to confirm ID\" drawn with its
component's key, as the section's components' agent knows them."
  (if (not section)
      text
    (replace-regexp-in-string (concat "\\(\\`\\|[^A-Za-z0-9_./-]\\)" (regexp-quote section) "/\\([A-Za-z0-9_.-]\\)")
                              "\\1\\2" text t)))

(defun agent-ui--section-keys (section)
  "The keys of the current canvas's components in SECTION, in their order.
SECTION is a name; nil: its own."
  (seq-filter (lambda (key) (equal (agent-ui-key-section key) section)) agent-ui--order))

(defun agent-ui--where (&optional section)
  "The current canvas, or its SECTION, as said in a message."
  (if section
      (format "section %s of canvas %s" section agent-ui--canvas-name)
    (format "canvas %s" agent-ui--canvas-name)))

(defun agent-ui--entry (id)
  "The current canvas's component ID (in `agent-ui--in-section').
Or of key ID; an error naming the others if none."
  (let ((key (agent-ui--key id agent-ui--in-section)))
    (or (and (stringp id) (gethash key agent-ui--entries))
        (let ((section (if (stringp key) (agent-ui-key-section key) agent-ui--in-section)))
          (agent-ui--fail "no component %s in %s; its components: %s"
                          (agent-ui--show-value (if (stringp key) (agent-ui-key-id key) id))
                          (agent-ui--where section)
                          (if-let* ((keys (agent-ui--section-keys section)))
                              (mapconcat #'agent-ui-key-id keys ", ")
                            "none"))))))

;; ====== A PANEL'S CHILDREN ======
;; A panel's children are components too, each its own id, unique in its
;; canvas (in its section): they're shown, updated, appended to, removed by
;; it, their panel (the canvas's component holding them) redrawn; their
;; sources started and stopped with them, by their keys.

(defun agent-ui--descendants (component)
  "COMPONENT's children, theirs...: a flat list."
  (cl-loop for child in (and (listp component) (plist-get component :children))
           when (agent-ui--plist-p child)
           append (cons child (agent-ui--descendants child))))

(defun agent-ui--children-named (component &optional id)
  "COMPONENT with each child of its (a panel's) without an id given one.
By its place: ID.N (ID COMPONENT's id, N from 1), its own children the same.
Their buttons, keys and updates are then theirs, not their panel's."
  (let ((id (or id (plist-get component :id)))
        (children (and (listp component) (plist-get component :children))))
    (if (not (and (stringp id) (consp children) (proper-list-p children)))
        component
      (let ((taken (delq nil (mapcar (lambda (c) (plist-get c :id)) (agent-ui--descendants component)))))
        (plist-put (copy-sequence component) :children
                   (cl-loop for child in children
                            for i from 1
                            collect (if (not (agent-ui--plist-p child))
                                        child
                                      (agent-ui--children-named
                                       (if (plist-get child :id)
                                           child
                                         (let ((new (format "%s.%d" id i)))
                                           (while (member new taken) (setq new (concat new "_")))
                                           (push new taken)
                                           (plist-put (copy-sequence child) :id new)))))))))))

(defun agent-ui--find-child (component id)
  "The descendant of COMPONENT with id ID, or nil."
  (seq-find (lambda (child) (equal (plist-get child :id) id)) (agent-ui--descendants component)))

(defun agent-ui--replace-child (component id new)
  "COMPONENT with its descendant ID replaced by NEW (removed, NEW nil)."
  (if (not (plist-get component :children))
      component
    (plist-put (copy-sequence component) :children
               (delq nil (mapcar (lambda (child)
                                   (if (equal (plist-get child :id) id)
                                       new
                                     (agent-ui--replace-child child id new)))
                                 (plist-get component :children))))))

(defun agent-ui--owner (id)
  "The current canvas's component (its entry) holding child ID.
In `agent-ui--in-section'; or of key ID; else nil."
  (let ((key (agent-ui--key id agent-ui--in-section)))
    (seq-find (lambda (entry) (agent-ui--find-child (agent-ui--entry-component entry) (agent-ui-key-id key)))
              (mapcar (lambda (top) (gethash top agent-ui--entries))
                      (agent-ui--section-keys (agent-ui-key-section key))))))

(defun agent-ui--resolve (id)
  "Component ID of the current canvas (in `agent-ui--in-section').
Or of key ID: (ENTRY . CHILD), CHILD nil for one of the canvas's own,
else the child of ENTRY's panel.  An error if none."
  (let ((key (and (stringp id) (agent-ui--key id agent-ui--in-section))))
    (if-let* ((entry (and key (gethash key agent-ui--entries))))
        (cons entry nil)
      (if-let* ((owner (and key (agent-ui--owner key))))
          (cons owner (agent-ui--find-child (agent-ui--entry-component owner) (agent-ui-key-id key)))
        (agent-ui--entry id)))))

;; ====== WHERE A COMPONENT IS ======

(defun agent-ui--component-at-point ()
  "Return the key of the component at point, in a canvas.
Its id; in a section, SECTION/ID: a panel's child's, if it's in one."
  (let ((top (or (get-text-property (point) 'agent-ui-id)
                 (and (not (bobp)) (get-text-property (1- (point)) 'agent-ui-id))))
        (child (get-text-property (point) 'agent-ui-child)))
    (cond (child (agent-ui--key child (agent-ui-key-section top)))
          (top)
          (t (user-error "No component here")))))

(defun agent-ui--component-start (canvas id)
  "Return where the component of key ID starts in CANVAS, or nil.
A panel's child: its text's first character."
  (with-current-buffer canvas
    (when-let* ((found (let ((agent-ui--in-section nil))
                         (ignore-error agent-ui-error (agent-ui--resolve id))))
                (start (marker-position (agent-ui--entry-start (car found)))))
      (if (not (cdr found))
          start
        (let ((child (plist-get (cdr found) :id))
              (end (marker-position (agent-ui--entry-end (car found))))
              (pos start))
          (while (and (< pos end) (not (equal (get-text-property pos 'agent-ui-child) child)))
            (setq pos (next-single-property-change pos 'agent-ui-child nil end)))
          (and (< pos end) pos))))))

;; Its link, agent-ui://canvas/NAME#ID, in the agent's reply ([the build](...)):
;; a link agent-shell draws, and opens with `browse-url' (its handler:
;; `agent-ui-open-link', agent-ui-snapshot.el).

(defun agent-ui-link (canvas &optional id)
  "The link to CANVAS (its name) and, with ID, to its component ID."
  (concat "agent-ui://canvas/" (url-hexify-string canvas)
          (if id (concat "#" (url-hexify-string id)) "")))

(defun agent-ui--children-started (component &optional section)
  "COMPONENT's descendants shown (in SECTION).
Their sources started (`agent-ui-shown-functions', with their keys)."
  (dolist (child (agent-ui--descendants component))
    (when (plist-get child :id)
      (agent-ui--run-hook agent-ui--shown-handlers 'agent-ui-shown-functions (agent-ui--key (plist-get child :id) section) child))))

(defun agent-ui--children-stopped (component &optional keep section)
  "COMPONENT's descendants (in SECTION) gone, but those whose ids are in KEEP:
their sources stopped (`agent-ui-removed-functions', with their keys)."
  (dolist (child (agent-ui--descendants component))
    (let ((id (plist-get child :id)))
      (when (and id (not (member id keep)))
        (agent-ui--run-hook agent-ui--removed-handlers 'agent-ui-removed-functions (agent-ui--key id section))))))

(defun agent-ui--children-changed (old new &optional section)
  "A panel (in SECTION) changed from OLD to NEW.
The children gone stopped, the new ones started (those staying, left
running)."
  (let ((old-ids (delq nil (mapcar (lambda (c) (plist-get c :id)) (agent-ui--descendants old))))
        (new-ids (delq nil (mapcar (lambda (c) (plist-get c :id)) (agent-ui--descendants new)))))
    (agent-ui--children-stopped old new-ids section)
    (dolist (child (agent-ui--descendants new))
      (when (and (plist-get child :id) (not (member (plist-get child :id) old-ids)))
        (agent-ui--run-hook agent-ui--shown-handlers 'agent-ui-shown-functions (agent-ui--key (plist-get child :id) section) child)))))

(defun agent-ui--ids-free (component section &optional except)
  "An error if an id of COMPONENT or its descendants is taken in SECTION.
That's SECTION of the current canvas (but by the component of key EXCEPT,
its own place)."
  (let ((keys (agent-ui--section-keys section)))
    (dolist (id (cons (plist-get component :id)
                      (delq nil (mapcar (lambda (c) (plist-get c :id)) (agent-ui--descendants component)))))
      (when id
        (dolist (top keys)
          (unless (equal top except)
            (let ((other (agent-ui--entry-component (gethash top agent-ui--entries))))
              (when (or (and (equal (agent-ui-key-id top) id) (not (equal id (plist-get component :id))))
                        (agent-ui--find-child other id))
                (agent-ui--fail "the id %s is taken in %s" (agent-ui--show-value id) (agent-ui--where section))))))))))

(defun agent-ui--check-id (id)
  "An error unless ID is letters, digits, -, _ or ., as a string."
  (unless (and (stringp id) (string-match-p "\\`[A-Za-z0-9_.-]+\\'" id))
    (agent-ui--fail "an id is letters, digits, -, _ or ., not %s" (agent-ui--show-value id))))

(defun agent-ui--new-id (type)
  "A new id for a component of TYPE, in `agent-ui--in-section'."
  (let (id)
    (while (gethash (agent-ui--key (setq id (format "%s-%d" type (cl-incf agent-ui--counter))) agent-ui--in-section)
                    agent-ui--entries))
    id))

(defun agent-ui--actions-handled-p (actions)
  "Whether one of ACTIONS, as given (maybe wrong), names a handler, or a value."
  (and (proper-list-p actions)
       (seq-some (lambda (action)
                   (and (agent-ui--plist-p action)
                        (or (plist-member action :handler) (plist-member action :value))))
                 actions)))

(defun agent-ui--checked (component)
  "COMPONENT, if it's right (its type known, its properties right).
Else an error saying what's wrong.  Its :type a string, as JSON gives
it."
  (let ((type (agent-ui-type (plist-get component :type))))
    (agent-ui-check type component)
    (let ((title (plist-get component :title))
          (caption (plist-get component :caption)))
      (when (and title (not (stringp title)))
        (agent-ui--fail "a title is text, not %s" (agent-ui--show-value title)))
      (when (and caption (not (stringp caption)))
        (agent-ui--fail "a caption is text, not %s" (agent-ui--show-value caption))))
    (when-let* ((source (plist-get component :source)))
      (funcall agent-ui-check-source-function source))
    ;; Its panel's children's too: started once it's in, a wrong one failed
    ;; then, half shown.  Their handlers as well: wrong actions aren't drawn.
    (dolist (child (agent-ui--descendants component))
      (condition-case err
          (progn
            (when-let* ((source (plist-get child :source)))
              (funcall agent-ui-check-source-function source))
            (when (agent-ui--actions-handled-p (plist-get child :actions))
              (agent-ui-check-actions (plist-get child :actions))))
        (agent-ui-error
         (agent-ui--fail "panel: child %s: %s" (or (plist-get child :id) (plist-get child :type))
                         (agent-ui-error-message err)))))
    (when-let* ((actions (plist-get component :actions)))
      (agent-ui-check-actions actions))
    (when-let* ((close (plist-get component :close)))
      (agent-ui-check-close close type))
    (when-let* ((with (plist-get component :with)))
      (unless (and (stringp with) (string-match-p "\\`[A-Za-z0-9_.-]+\\'" with))
        (agent-ui--fail "with: the id of the question it's shown with, not %s" (agent-ui--show-value with))))
    (agent-ui--prepared (plist-put (copy-sequence component) :type (symbol-name (agent-ui-type-name type))))))

(defun agent-ui--full-names (component)
  "COMPONENT with its files by their full names, under the agent's directory.
That's `agent-ui-file-directory': drawn later, wherever the canvas's
directory is; a :here one with none given, that directory, now."
  (let ((component (copy-sequence component)))
    (dolist (prop (agent-ui-type-props (agent-ui-type (plist-get component :type))))
      (when (eq (agent-ui-prop-kind prop) 'file)
        (let ((key (agent-ui-prop-key prop)))
          (cond
           ((stringp (plist-get component key))
            (setq component (plist-put component key (expand-file-name (plist-get component key)
                                                                   agent-ui-file-directory))))
           ((eq (agent-ui-prop-default prop) :here)
            (setq component (plist-put component key
                                     (file-name-as-directory
                                      (expand-file-name (or agent-ui-file-directory default-directory))))))))))
    component))

(defun agent-ui--source-dir (component)
  "COMPONENT with its source's dir a full name.
That's while `agent-ui-file-directory' is known (a request: the agent's
directory; a project dashboard's root): a relative one under it, none it.
Its source ran in its canvas's directory (that of whatever buffer was
current when the canvas was made)."
  (let ((source (plist-get component :source)))
    (if (and agent-ui-file-directory
             (agent-ui--plist-p source)
             (or (null (plist-get source :dir)) (stringp (plist-get source :dir))))
        (plist-put (copy-sequence component) :source
                   (plist-put (copy-sequence source) :dir
                              (file-name-as-directory
                               (expand-file-name (or (plist-get source :dir) ".") agent-ui-file-directory))))
      component)))

(defun agent-ui--prepared (component)
  "COMPONENT as it's kept.
Its files by their full names (`agent-ui--full-names'), its type's
:prepare, if it has one, its source's dir (`agent-ui--source-dir'); its
panel's children's too."
  (let* ((type (agent-ui-type (plist-get component :type)))
         (component (agent-ui--full-names component))
         (component (if-let* ((fn (agent-ui-type-prepare type))) (funcall fn component) component))
         (component (agent-ui--source-dir component))
         (children (plist-get component :children)))
    (if (and children (listp children))
        (plist-put (copy-sequence component) :children
                   (mapcar (lambda (c) (if (and (agent-ui--plist-p c) (plist-get c :type)) (agent-ui--prepared c) c))
                           children))
      component)))

(cl-defun agent-ui-show (component &key canvas section)
  "Show COMPONENT, a plist (:type, :id, :title, its type's properties).
It's shown in CANVAS (a buffer or a name; default
`agent-ui-default-canvas'), in its SECTION (a name; nil: the canvas's
own, see SECTIONS below).  A component
with its id there already is replaced in its place; a new one goes at the
end (of its section), drawn at once, and the canvas is shown if it's in no
window (`agent-ui-display-function').  Without an id, one is made.  Returns
the id.  Signals `agent-ui-error' if COMPONENT is wrong."
  (agent-ui--within (canvas section t)
    (let* ((section agent-ui--in-section)
           (id (or (plist-get component :id)
                   (agent-ui--new-id (plist-get component :type))))
           ;; Its children without an id given theirs.
           (component (agent-ui--children-named component id))
           (given component)
           (component (agent-ui--checked component))
           (component (plist-put component :id id))
           (given (plist-put (plist-put (copy-sequence given) :id id) :type (plist-get component :type)))
           (key (progn (agent-ui--check-id id) (agent-ui--key id section)))
           (entry (gethash key agent-ui--entries))
           (owner (and (not entry) (agent-ui--owner key))))
      (cond
       (owner
        ;; A panel's child: replaced in its place, its panel redrawn.
        (let ((old (agent-ui--find-child (agent-ui--entry-component owner) id)))
          ;; The panel with it replaced: its own children's ids checked too.
          (agent-ui--ids-free (agent-ui--replace-child (agent-ui--entry-component owner) id component)
                              section (agent-ui--entry-id owner))
          (setf (agent-ui--entry-component owner)
                (agent-ui--checked (agent-ui--replace-child (agent-ui--entry-component owner) id component))
                (agent-ui--entry-shown owner)
                (agent-ui--replace-child (or (agent-ui--entry-shown owner) (agent-ui--entry-component owner))
                                         id given))
          (agent-ui--run-hook agent-ui--removed-handlers 'agent-ui-removed-functions key)
          (agent-ui--children-stopped old nil section)
          (agent-ui--show-if-hidden)
          (agent-ui--dirty (list (agent-ui--entry-id owner)))))
       (entry
          (progn
            (agent-ui--ids-free component section key)
            (agent-ui--children-stopped (agent-ui--entry-component entry) nil section)
            (setf (agent-ui--entry-component entry) component
                  (agent-ui--entry-shown entry) given)
            (agent-ui--show-if-hidden)
            (agent-ui--dirty (list key))))
       (t
        (agent-ui--ids-free component section)
        (when (>= (length (agent-ui--section-keys section)) agent-ui-max-components)
          (agent-ui--fail "%s has %d components, the most it holds: remove some"
                          (agent-ui--where section) agent-ui-max-components))
        (let ((room (agent-ui--make-room (agent-ui--section-tail section))))
          (setq entry (agent-ui--make-entry :id key :component component :start (car room) :end (cdr room)
                                            :shown given :part agent-ui--in-part))
          (puthash key entry agent-ui--entries)
          (setq agent-ui--order (append agent-ui--order (list key)))
          ;; Drawn first, then the canvas shown if it's in no window: what
          ;; shows it sees what it shows (a session's views laid out by what
          ;; they hold); drawn again at its window's width then.
          (agent-ui--draw entry (agent-ui--context))
          (unless (agent-ui--window)
            (agent-ui--display (current-buffer)))
          (agent-ui--section-counted section)
          (agent-ui--animate))))
      (agent-ui--run-hook agent-ui--shown-handlers 'agent-ui-shown-functions key component)
      (agent-ui--children-started component section)
      (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook)
      id)))

(cl-defun agent-ui-update (id patch &key canvas section)
  "Change component ID of CANVAS (in its SECTION) by PATCH.
PATCH as in `agent-ui-merge'; redrawn `agent-ui-redraw-delay' from now,
unless PATCH leaves it as it was.  Returns ID.
Signals `agent-ui-error' if there's no such component or the change makes it
wrong (then it's unchanged)."
  (agent-ui--within (canvas section)
    (agent-ui--change id (lambda (component) (agent-ui-merge component patch)))))

(defun agent-ui--change (id change)
  "Component ID of the current canvas (or a panel's child) changed by CHANGE.
CHANGE is a function of it returning it changed: checked, its panel's children
started or stopped as they came or went, redrawn soon.  Returns ID.
Left as it was (a poll's output the same as last time, a value set again):
not redrawn, nor `agent-ui-changed-hook' run.  Each change was a redraw, a
save of the whole canvas and its pane's views measured again, for nothing."
  (pcase-let* ((`(,entry . ,child) (agent-ui--resolve id))
               (key (agent-ui--entry-id entry))
               (section (agent-ui-key-section key))
               (old (or child (agent-ui--entry-component entry)))
               (new (agent-ui--checked (agent-ui--children-named (funcall change old) (plist-get old :id)))))
    (if (equal new old)
        (agent-ui--show-if-hidden)
      (if child
          (let ((replaced (agent-ui--replace-child (agent-ui--entry-component entry) (plist-get child :id) new)))
            (agent-ui--ids-free replaced section key)
            (setf (agent-ui--entry-component entry) (agent-ui--checked replaced)))
        (agent-ui--ids-free new section key)
        (setf (agent-ui--entry-component entry) new))
      (agent-ui--children-changed old new section)
      (agent-ui--show-if-hidden)
      (agent-ui--dirty (list key))
      (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook))
    id))

(cl-defun agent-ui-append (id patch &key canvas section)
  "Add PATCH's lists to component ID of CANVAS (in its SECTION).
See `agent-ui-append-to'; as `agent-ui-update' changes it."
  (agent-ui--within (canvas section)
    (agent-ui--change id (lambda (component) (agent-ui-append-to component patch)))))

(defun agent-ui--empty-p ()
  "Whether the current canvas has nothing: no component, no section."
  (not (or agent-ui--order agent-ui--sections)))

(defun agent-ui--close-if-empty ()
  "The current canvas, without components (nor sections) now.
Its panes close, as a pane does with its last tab (it stayed open,
empty, after a clear).  A
window that showed something else before goes back to it (another canvas
it's a tab beside, a session's: `agent-ui-share-window-functions'); one it
alone showed is deleted, but a frame's last.  The canvas itself stays, with
its session (unless `agent-ui-close-emptied-functions' say, once it's
emptied: `agent-ui--close-emptied'); the next component shown opens a pane
again.  A window showing it that isn't live now (another workspace's, in a
window configuration saved) closes once it shows it again: `agent-ui--shown'."
  (when (agent-ui--empty-p)
    (setq agent-ui--emptied t)
    (let ((canvas (current-buffer)))
      (dolist (window (get-buffer-window-list canvas nil t))
        (agent-ui--close-empty-window window canvas)))))

(defun agent-ui--close-empty-window (window canvas)
  "WINDOW, showing CANVAS left empty, closed (see `agent-ui--close-if-empty')."
  ;; The current buffer kept: deleting a selected window selects another,
  ;; its buffer current then (what called this goes on in the canvas).
  (save-current-buffer
    (when (and (window-live-p window) (eq (window-buffer window) canvas))
      (let* ((other (lambda (test)
                      (seq-some (lambda (entry) (and (buffer-live-p (car entry)) (not (eq (car entry) canvas))
                                                     (funcall test (car entry))))
                                (window-prev-buffers window))))
             (made (eq (car-safe (window-parameter window 'quit-restore)) 'window))
             (before (funcall other #'always))
             (canvas-before (funcall other (lambda (b) (eq (buffer-local-value 'major-mode b)
                                                           'agent-ui-canvas-mode)))))
        (cond ((and (not canvas-before) (or made (not before)) (eq (window-deletable-p window) t))
               (delete-window window))
              (before (switch-to-prev-buffer window 'bury)))))))

(defun agent-ui--close-emptied (canvas)
  "CANVAS, left without components, killed if it's to be.
That's if `agent-ui-close-emptied-functions' say so (its panes closed
already: `agent-ui--close-if-empty').  Called once what emptied it is
done, outside it: its buffer current no more."
  (when (and (buffer-live-p canvas)
             (with-current-buffer canvas (agent-ui--empty-p))
             (agent-ui--run-hook-until-success agent-ui--close-emptied-handlers 'agent-ui-close-emptied-functions canvas))
    (kill-buffer canvas)))

(cl-defun agent-ui-remove (id &key canvas section)
  "Remove component ID from CANVAS (from its SECTION).
Returns ID.  Its last one: CANVAS's panes closed, CANVAS killed if it's to be
\(`agent-ui--close-emptied')."
  (let ((buffer (agent-ui--buffer canvas)))
    (prog1 (agent-ui--within (canvas section) (agent-ui--remove id))
      (agent-ui--close-emptied buffer))))

(defun agent-ui--remove (id)
  "Remove component ID from the current canvas (see `agent-ui-remove').
The canvas kept.  Returns ID."
  (pcase (agent-ui--resolve id)
    (`(,owner . ,(and child (pred identity)))
     ;; A panel's child: out of its panel, redrawn.
     (let ((child-id (plist-get child :id))
           (section (agent-ui-key-section (agent-ui--entry-id owner))))
       (setf (agent-ui--entry-component owner)
             (agent-ui--checked (agent-ui--replace-child (agent-ui--entry-component owner) child-id nil))
             (agent-ui--entry-shown owner)
             (and (agent-ui--entry-shown owner) (agent-ui--replace-child (agent-ui--entry-shown owner) child-id nil)))
       (agent-ui--run-hook agent-ui--removed-handlers 'agent-ui-removed-functions (agent-ui--key child-id section))
       (agent-ui--children-stopped child nil section)
       (agent-ui--dirty (list (agent-ui--entry-id owner)))
       (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook)
       id))
    (`(,entry . ,_)
     (let* ((key (agent-ui--entry-id entry))
            (section (agent-ui-key-section key))
            (inhibit-read-only t))
       ;; Its text and the blank line after it.
       (agent-ui--replacing (agent-ui--entry-start entry) (agent-ui--entry-end entry))
       (delete-region (agent-ui--entry-start entry)
                      (min (point-max) (+ (agent-ui--entry-end entry) 2)))
       (set-marker (agent-ui--entry-start entry) nil)
       (set-marker (agent-ui--entry-end entry) nil)
       (remhash key agent-ui--entries)
       (setq agent-ui--order (delete key agent-ui--order)
             agent-ui--dirty (delete key agent-ui--dirty))
       (agent-ui--section-counted section)
       (agent-ui--animate)
       (agent-ui--run-hook agent-ui--removed-handlers 'agent-ui-removed-functions key)
       (agent-ui--children-stopped (agent-ui--entry-component entry) nil section)
       (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook)
       (agent-ui--close-if-empty)
       id))))

(cl-defun agent-ui-clear (&key canvas section)
  "Remove every component from CANVAS (if it's there), and its sections.
With SECTION (or CANVAS shown in another's section), that section's
components only.  CANVAS emptied: its panes closed, it killed if it's to be
\(`agent-ui--close-emptied')."
  (when (agent-ui--live-canvas-p canvas)
    (let ((buffer (agent-ui--buffer canvas)))
      (agent-ui--within (canvas section)
        ;; Each step in the canvas's own buffer, whatever the one before
        ;; made current (a hook selecting a window): its erase never
        ;; another's (an agent-shell session was erased whole so).
        (let ((self (current-buffer)))
          (if agent-ui--in-section
              (dolist (key (agent-ui--section-keys agent-ui--in-section))
                (with-current-buffer self (agent-ui--remove key)))
            (dolist (section (copy-sequence agent-ui--sections))
              (with-current-buffer self (agent-ui--remove-section section)))
            (dolist (id (copy-sequence agent-ui--order))
              (with-current-buffer self (agent-ui--remove id)))
            (with-current-buffer self
              (let ((inhibit-read-only t))
                (erase-buffer))
              (agent-ui--top-line)
              (agent-ui--run-hook agent-ui--cleared-handlers 'agent-ui-cleared-hook)
              (agent-ui--close-if-empty)))))
      (agent-ui--close-emptied buffer)))
  nil)

(cl-defun agent-ui-get (id &key canvas section)
  "Component ID of CANVAS (in its SECTION), a plist."
  (agent-ui--within (canvas section)
    (pcase-let ((`(,entry . ,child) (agent-ui--resolve id)))
      (copy-sequence (or child (agent-ui--entry-component entry))))))

(cl-defun agent-ui-shown-component (id &key canvas section)
  "Component ID of CANVAS (in its SECTION) as it was shown.
Before its updates, appends and its sources' changes (a panel's child
as its panel, or itself, was shown)."
  (agent-ui--within (canvas section)
    (pcase-let* ((`(,entry . ,child) (agent-ui--resolve id))
                 (shown (or (agent-ui--entry-shown entry) (agent-ui--entry-component entry))))
      (copy-sequence (if child (agent-ui--find-child shown (plist-get child :id)) shown)))))

(cl-defun agent-ui-components (&key canvas section)
  "CANVAS's components in order.
Its SECTION's; nil: its own, outside its sections: plists (:id ID :type
TYPE); none if it isn't there."
  (when (agent-ui--live-canvas-p canvas)
   (agent-ui--within (canvas section)
    (cl-loop for key in (agent-ui--section-keys agent-ui--in-section)
             for id = (agent-ui-key-id key)
             for component = (agent-ui--entry-component (gethash key agent-ui--entries))
             collect (list :id id :type (plist-get component :type))
             ;; A panel's children (with ids), after it.
             append (cl-loop for child in (agent-ui--descendants component)
                             when (plist-get child :id)
                             collect (list :id (plist-get child :id) :type (plist-get child :type) :panel id))))))

;; ====== SECTIONS ======
;; A canvas may be divided in sections, each under its divider: a rule
;; across the pane with its title and its state's mark (▾ review ● 3m ───).
;; The canvas's own components come first, then each section's, in their
;; order.  A section's components are its own: their ids too (another section
;; may have one so named).  The canvas keeps each by its key, SECTION/ID (an
;; id has no /: a key is never an id); its hooks, its buttons, its timers
;; get keys.  Each call (`agent-ui-show'...) is in a section, its :section,
;; or by keys (none given).  TAB (or RET, a click) on a divider folds its
;; section to it, and again unfolds it.  A section with no divider (its
;; :divider nil) keeps its components in their place among the others,
;; nothing drawn above them: what it shows draws its own (a titled
;; panel's border).  It's never folded: nothing would unfold it.
;;
;; A canvas, a session's, can be shown in a section of another
;; (`agent-ui-host'): everything shown in it (its session's other canvases
;; too) goes into that section, with no buffer or pane of its own; its
;; list, get and clear see that section only.

(cl-defstruct (agent-ui--section (:constructor agent-ui--make-section))
  "A section of a canvas: its NAME, TITLE, STATE (a symbol of
`agent-ui-section-states': its mark) and NOTE (after it), whether it's
FOLDED, where its divider is drawn (START and END markers, as an entry's: a
blank line after it), the OVERLAY hiding it folded, the canvas it HOSTS (a
name, or nil), what RET on its divider does (OPEN: a function, or nil:
folds it), what it says while it holds nothing (EMPTY: a line under its
divider, or nil), whether it has none (PLAIN: nothing drawn, its blank
line hidden)."
  name title state note folded start end overlay hosts open empty plain)

(defface agent-ui-section-title '((t :inherit agent-ui-title))
  "A section's title, on its divider."
  :group 'agent-ui)

(defface agent-ui-section-rule '((t :inherit agent-ui-muted))
  "A section's divider's rule."
  :group 'agent-ui)

(defconst agent-ui-section-states
  '((running "●" agent-ui-accent "running")
    (needs-you "◆" agent-ui-warning "needs you")
    (waiting "○" agent-ui-muted "waiting")
    (paused "‖" agent-ui-muted "paused")
    (done "✓" agent-ui-success "done")
    (failed "✗" agent-ui-error "failed"))
  "A section's states: (STATE MARK FACE WORDS).
Its MARK drawn after its title in FACE (running's glowing, as a
spinner), WORDS said over it.")

(defvar agent-ui-host-functions nil
  "Called with a canvas's name, a canvas's buffer and a section's name.
That's once the first is shown in that section (`agent-ui-host').")

(defconst agent-ui--host-handlers
  '(agent-ui--hosted-h)
  "Agent UI's own, called first where `agent-ui-host-functions' runs:
its session told (agent-ui-agent.el).")

(defvar-keymap agent-ui-section-map
  :doc "Keys of a section's divider."
  "TAB" #'agent-ui-section-toggle
  "<tab>" #'agent-ui-section-toggle
  "RET" #'agent-ui-section-open
  "<mouse-1>" #'agent-ui-section-toggle
  "<mouse-2>" #'agent-ui-section-toggle
  "<follow-link>" 'mouse-face)

(defun agent-ui--find-section (name)
  "The current canvas's section NAME, or nil."
  (and name (seq-find (lambda (section) (equal (agent-ui--section-name section) name)) agent-ui--sections)))

(defun agent-ui--check-section-name (name)
  "NAME if it's a section's (as an id: letters, digits, -, _ or .).
Else an error."
  (unless (and (stringp name) (<= (length name) 60) (string-match-p "\\`[A-Za-z0-9_.-]+\\'" name))
    (agent-ui--fail "a section's name is letters, digits, -, _ or ., not %s" (agent-ui--show-value name)))
  name)

(defun agent-ui--check-state (state)
  "STATE, a section's, as a symbol of `agent-ui-section-states'.
It's a symbol or a string; nil: none; else an error."
  (let ((symbol (if (stringp state) (intern-soft state) state)))
    (cond ((memq state '(nil :false)) nil)
          ((assq symbol agent-ui-section-states) symbol)
          (t (agent-ui--fail "a section's state is one of %s, or none; not %s"
                             (mapconcat (lambda (s) (symbol-name (car s))) agent-ui-section-states ", ")
                             (agent-ui--show-value state))))))

(defun agent-ui--section-tail (section)
  "Where what's added at the end of SECTION goes.
SECTION is a name; nil: the canvas's own components.  After its last
component's blank line, else after its divider's; the canvas's own, else
at its start, under its top line."
  (if-let* ((last (car (last (agent-ui--section-keys section)))))
      (+ (agent-ui--entry-end (gethash last agent-ui--entries)) 2)
    (if section
        (+ (agent-ui--section-end (agent-ui--find-section section)) 2)
      (agent-ui--start))))

(defun agent-ui--make-room (pos)
  "Room at POS of the current canvas for something new before what's there:
its blank line inserted, a divider starting at POS moved after it.  Returns
\(START . END): markers at POS, END following what's inserted at it."
  (let ((inhibit-read-only t)
        (next (seq-find (lambda (section) (= (agent-ui--section-start section) pos)) agent-ui--sections)))
    (save-excursion
      (goto-char pos)
      (insert "\n\n"))
    (when next
      (set-marker (agent-ui--section-start next) (+ pos 2)))
    (cons (copy-marker pos) (copy-marker pos t))))

(defun agent-ui--divider (section ctx)
  "SECTION's divider, drawn for CTX.
Its fold's arrow, its title, its state's mark, its note, folded how
many components it holds, a rule to the width."
  (let* ((width (max 10 (or (plist-get ctx :width) agent-ui-default-width)))
         (folded (agent-ui--section-folded section))
         (state (assq (agent-ui--section-state section) agent-ui-section-states))
         (note (agent-ui--section-note section))
         (held (and folded (length (agent-ui--section-keys (agent-ui--section-name section)))))
         (help (format "TAB: %s this section%s" (if folded "unfold" "fold")
                       (if (agent-ui--section-open section) "; RET: open what it shows" "")))
         (one-line (lambda (text) (replace-regexp-in-string "[\n\r]+" " " text)))
         (head (concat (propertize (if folded "▸" "▾") 'face 'agent-ui-muted 'help-echo help)
                       (propertize " " 'help-echo help)
                       (propertize (funcall one-line (or (agent-ui--section-title section) (agent-ui--section-name section)))
                                   'face 'agent-ui-section-title 'help-echo help)
                       (when state
                         (concat " " (propertize (if (eq (car state) 'running)
                                                     (agent-ui-spinner ctx (nth 2 state))
                                                   (propertize (nth 1 state) 'face (nth 2 state)))
                                                 'help-echo (nth 3 state))))
                       (when (and note (not (string-empty-p note)))
                         (concat " " (propertize (funcall one-line note) 'face 'agent-ui-muted 'help-echo help)))
                       (when (and held (> held 0))
                         (propertize (format " · %d hidden" held) 'face 'agent-ui-muted 'help-echo help))))
         (head (agent-ui-truncate head (- width 2))))
    (concat (propertize head 'mouse-face 'highlight)
            " "
            (propertize (make-string (max 1 (- width (string-width head) 1)) ?─)
                        'face 'agent-ui-section-rule 'help-echo help)
            ;; Holding nothing, unfolded: what it says then, under it.
            (when-let* ((empty (agent-ui--section-empty section))
                        ((not (string-empty-p empty)))
                        ((not folded))
                        ((null (agent-ui--section-keys (agent-ui--section-name section)))))
              (concat "\n\n" (propertize (agent-ui-truncate (funcall one-line empty) width)
                                          'face 'agent-ui-muted 'help-echo help))))))

(defun agent-ui--draw-section (section ctx)
  "Draw SECTION's divider again for CTX, in its place.
As `agent-ui--draw' a component.  One with none (PLAIN): nothing, its
line and the blank line after it hidden, its components where they'd be
without it."
  (agent-ui--drawn-at ctx section)
  (let* ((inhibit-read-only t)
         (start (agent-ui--section-start section))
         (end (agent-ui--section-end section))
         (places (agent-ui--places-in start end))
         (plain (agent-ui--section-plain section)))
    (save-excursion
      (delete-region start end)
      (goto-char start)
      (unless plain
        (insert (propertize (agent-ui--even (agent-ui--divider section ctx))
                            'agent-ui-section (agent-ui--section-name section)
                            'keymap agent-ui-section-map)))
      (set-marker end (point))
      ;; Its line's end and the blank line after it (`agent-ui--make-room'):
      ;; hidden with no divider, shown with one.
      (let ((after (min (point-max) (+ end 2))))
        (if plain
            (put-text-property end after 'invisible t)
          (remove-text-properties end after '(invisible nil)))))
    (when places
      (agent-ui--restore-places places start end))))

(defun agent-ui--dirty-section (section)
  "SECTION's divider redrawn soon (with the components by then)."
  (cl-pushnew (agent-ui--section-name section) agent-ui--dirty-sections :test #'equal)
  (agent-ui--dirty nil))

(defun agent-ui--section-counted (name)
  "A component came into section NAME (a name; nil: none) or left it.
Its divider redrawn if it says how many it holds (folded) or what it says
holding nothing (empty), its fold kept on what it holds."
  (when-let* ((section (agent-ui--find-section name)))
    (when (or (agent-ui--section-folded section) (agent-ui--section-empty section))
      (agent-ui--dirty-section section)))
  (agent-ui--fold-refresh))

;; ------ Folding ------

(defun agent-ui--fold-refresh ()
  "The current canvas's folded sections hidden but their dividers.
From the end of a divider's line to the next divider (or the canvas's
end).  Before the components of a section with no divider, the blank
line before them kept: they aren't the folded one's, nor under its
divider."
  (cl-loop for (section . rest) on agent-ui--sections
           do (let ((overlay (agent-ui--section-overlay section)))
                (if (not (agent-ui--section-folded section))
                    (when overlay
                      (delete-overlay overlay)
                      (setf (agent-ui--section-overlay section) nil))
                  (let* ((beg (min (point-max) (1+ (agent-ui--section-end section))))
                         ;; What's shown after it: a divider, or the
                         ;; components of a section with none (one with
                         ;; none holding nothing shows nothing: hidden too).
                         (after (seq-find (lambda (s) (or (not (agent-ui--section-plain s))
                                                          (agent-ui--section-keys (agent-ui--section-name s))))
                                          rest))
                         (end (cond ((null after) (point-max))
                                    ;; Up to the blank line before the
                                    ;; next section (this one's last).
                                    ((agent-ui--section-plain after)
                                     (max beg (1- (agent-ui--section-start (car rest)))))
                                    (t (agent-ui--section-start after)))))
                    (if overlay
                        (move-overlay overlay beg end)
                      (setq overlay (make-overlay beg end nil t nil))
                      (overlay-put overlay 'invisible t)
                      (overlay-put overlay 'agent-ui-fold (agent-ui--section-name section))
                      (overlay-put overlay 'isearch-open-invisible #'agent-ui--fold-opened)
                      (setf (agent-ui--section-overlay section) overlay)))))))

(defun agent-ui--fold (section fold)
  "SECTION of the current canvas folded (FOLD non-nil) or unfolded.
Its divider redrawn; folded, the points inside it put on its divider.
One with no divider (PLAIN) is never folded: nothing would unfold it."
  (let ((fold (and fold (not (agent-ui--section-plain section)) t)))
    (unless (eq fold (agent-ui--section-folded section))
      (setf (agent-ui--section-folded section) fold)
      (agent-ui--fold-refresh)
      (when-let* ((fold)
                  (overlay (agent-ui--section-overlay section))
                  (divider (marker-position (agent-ui--section-start section))))
        (let ((inside (lambda (pos) (and (>= pos (overlay-start overlay)) (< pos (overlay-end overlay))))))
          (when (funcall inside (point))
            (goto-char divider))
          (dolist (window (get-buffer-window-list (current-buffer) nil t))
            (when (funcall inside (window-point window))
              (set-window-point window divider)))))
      (agent-ui--dirty-section section))))

(defun agent-ui--fold-opened (overlay)
  "OVERLAY's section unfolded: isearch found something in it."
  (with-current-buffer (overlay-buffer overlay)
    (when-let* ((section (agent-ui--find-section (overlay-get overlay 'agent-ui-fold))))
      (agent-ui--fold section nil)
      (agent-ui--flush))))

(defun agent-ui-section-toggle (&optional event)
  "Fold the section whose divider is at point (or EVENT's, a click).
Or unfold it."
  (interactive (list last-nonmenu-event))
  (let* ((mouse (mouse-event-p event))
         (pos (if mouse (posn-point (event-end event)) (point)))
         (buffer (if mouse (window-buffer (posn-window (event-end event))) (current-buffer))))
    (with-current-buffer buffer
      (when mouse
        (deactivate-mark))
      (let ((section (agent-ui--find-section (get-text-property pos 'agent-ui-section))))
        (unless section
          (user-error "No section's divider here"))
        (agent-ui--fold section (not (agent-ui--section-folded section)))
        (agent-ui--flush)))))

(defun agent-ui-section-open ()
  "What RET on the section's divider at point does.
Its :open (its session, an agent workflow's agent's), else fold it, or
unfold it."
  (interactive)
  (let ((section (agent-ui--find-section (get-text-property (point) 'agent-ui-section))))
    (unless section
      (user-error "No section's divider here"))
    (if-let* ((open (agent-ui--section-open section)))
        (funcall open)
      (agent-ui-section-toggle))))

(defun agent-ui-reveal (id &optional canvas)
  "Component ID of CANVAS (default: the current buffer, ID a key) in view.
Its section unfolded, drawn, each window showing CANVAS scrolled to it
if it starts out of its view."
  (agent-ui--in (or canvas (current-buffer))
    (pcase-let ((`(,entry . ,_) (agent-ui--resolve id)))
      (when-let* ((section (agent-ui--find-section (agent-ui-key-section (agent-ui--entry-id entry)))))
        (agent-ui--fold section nil))
      (agent-ui--flush)
      (let ((pos (marker-position (agent-ui--entry-start entry))))
        (dolist (window (get-buffer-window-list (current-buffer) nil t))
          (unless (pos-visible-in-window-p pos window)
            (set-window-start window (save-excursion (goto-char pos) (line-beginning-position)))))))))

;; ------ Making, changing, removing ------

(cl-defun agent-ui-section (canvas name &key (title nil title-p) (state nil state-p) (note nil note-p)
                                   (folded nil folded-p) (open nil open-p) (empty nil empty-p)
                                   (divider nil divider-p) after)
  "Make section NAME of CANVAS, or change it.
CANVAS is a buffer, or a canvas's name: made if it isn't there.  TITLE:
what its divider says (default: NAME); STATE: its mark, one of
`agent-ui-section-states' (`running', `needs-you', `waiting', `paused',
`done', `failed'; nil: none); NOTE: a few words after it (3m); FOLDED:
folded to its divider; OPEN: a function RET on its divider calls (else
RET folds it, as TAB); EMPTY: a line it shows under its divider while it
holds nothing (an agent's that has shown nothing yet).  DIVIDER nil (or
:false): none, nothing drawn above its components (they draw their own:
a titled panel), only their place among the others its own (t, the
default: one); with none, its TITLE, STATE, NOTE, OPEN and EMPTY show
nothing (kept for a divider given later), and it's never FOLDED (nothing
would unfold it).  A new one goes AFTER section AFTER (its components),
else at the end; the canvas shown if it's in no window.  Given again,
only what's given changes.  Returns NAME.  Signals `agent-ui-error' if
something's wrong."
  (agent-ui--check-section-name name)
  (dolist (text (list (and title-p title) (and note-p note) (and empty-p empty)))
    (when (and text (not (stringp text)))
      (agent-ui--fail "section %s: a title or a note is text, not %s" name (agent-ui--show-value text))))
  (let ((state (and state-p (agent-ui--check-state state))))
    (agent-ui--within (canvas nil t)
      (when agent-ui--in-section
        (agent-ui--fail "canvas %s is shown in section %s of canvas %s: it has no sections"
                        canvas agent-ui--in-section agent-ui--canvas-name))
      (if-let* ((section (agent-ui--find-section name)))
          (progn
            ;; Its divider first: one with none is never folded, its
            ;; FOLDED, given with it, as it then is.
            (when divider-p
              (setf (agent-ui--section-plain section) (and (memq divider '(nil :false)) t))
              (when (agent-ui--section-plain section)
                (agent-ui--fold section nil)))
            (when title-p (setf (agent-ui--section-title section) title))
            (when state-p (setf (agent-ui--section-state section) state))
            (when note-p (setf (agent-ui--section-note section) note))
            (when folded-p (agent-ui--fold section folded))
            (when open-p (setf (agent-ui--section-open section) open))
            (when empty-p (setf (agent-ui--section-empty section) empty))
            (agent-ui--dirty-section section)
            (agent-ui--animate))
        (when (and after (not (agent-ui--find-section after)))
          (agent-ui--fail "canvas %s has no section %s to put %s after" agent-ui--canvas-name
                          (agent-ui--show-value after) name))
        (let* ((plain (and divider-p (memq divider '(nil :false)) t))
               (room (agent-ui--make-room (if after (agent-ui--section-tail after) (point-max))))
               (section (agent-ui--make-section :name name :title title :state state :note note :open open
                                                :empty empty :folded (and folded (not plain) t)
                                                :start (car room) :end (cdr room) :plain plain))
               (at (and after (1+ (cl-position after agent-ui--sections
                                               :key #'agent-ui--section-name :test #'equal)))))
          (setq agent-ui--sections (if at
                                       (append (seq-take agent-ui--sections at) (list section)
                                               (seq-drop agent-ui--sections at))
                                     (append agent-ui--sections (list section))))
          (unless (agent-ui--window)
            (agent-ui--display (current-buffer)))
          (agent-ui--draw-section section (agent-ui--context))
          (agent-ui--fold-refresh)
          (agent-ui--animate)))
      (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook)
      name)))

(defun agent-ui-sections (&optional canvas)
  "CANVAS's sections, in order.
Plists (:name :title :state :note :folded :hosts :empty :divider
:components), :divider nil for one with none, :components how many it
holds; none if it isn't there."
  (when-let* ((buffer (ignore-error agent-ui-error (agent-ui--canvas-buffer canvas nil))))
    (with-current-buffer buffer
      (mapcar (lambda (section)
                (list :name (agent-ui--section-name section)
                      :title (or (agent-ui--section-title section) (agent-ui--section-name section))
                      :state (agent-ui--section-state section)
                      :note (agent-ui--section-note section)
                      :folded (agent-ui--section-folded section)
                      :hosts (agent-ui--section-hosts section)
                      :empty (agent-ui--section-empty section)
                      :divider (not (agent-ui--section-plain section))
                      :components (length (agent-ui--section-keys (agent-ui--section-name section)))))
              agent-ui--sections))))

(defun agent-ui--remove-section (section)
  "SECTION of the current canvas gone.
Its components, its divider; the canvas it hosted, on its own again."
  (let ((name (agent-ui--section-name section))
        (inhibit-read-only t))
    (dolist (key (agent-ui--section-keys name))
      (agent-ui--remove key))
    (delete-region (agent-ui--section-start section)
                   (min (point-max) (+ (agent-ui--section-end section) 2)))
    (set-marker (agent-ui--section-start section) nil)
    (set-marker (agent-ui--section-end section) nil)
    (when (agent-ui--section-overlay section)
      (delete-overlay (agent-ui--section-overlay section)))
    (setq agent-ui--sections (delq section agent-ui--sections)
          agent-ui--dirty-sections (delete name agent-ui--dirty-sections)
          agent-ui--hosts (seq-remove (lambda (host) (and (eq (cadr host) (current-buffer)) (equal (cddr host) name)))
                                      agent-ui--hosts))
    (agent-ui--fold-refresh)
    (agent-ui--animate)))

(defun agent-ui-remove-section (canvas name)
  "Remove section NAME of CANVAS.
Its components, its divider; the canvas it hosted (`agent-ui-host') gets
its own again, with its next component.  CANVAS emptied: its panes
closed, it killed if it's to be.  Returns NAME."
  (let ((buffer (agent-ui--canvas-buffer canvas nil)))
    (with-current-buffer buffer
      (let ((section (or (agent-ui--find-section name)
                         (agent-ui--fail "canvas %s has no section %s" agent-ui--canvas-name (agent-ui--show-value name)))))
        (agent-ui--remove-section section)
        (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook)
        (agent-ui--close-if-empty)))
    (agent-ui--close-emptied buffer)
    name))

;; ------ A canvas shown in another's section ------

(defun agent-ui--hosted (canvas)
  "Where CANVAS (a name) is shown, if it's in a section of another.
That's `agent-ui-host': (BUFFER SECTION PART), PART the session's other canvas
it is (\"ask\" for \"SESSION / ask\"), nil for its own; else nil."
  (when (stringp canvas)
    (cl-loop for (name buffer . section) in agent-ui--hosts
             for prefix = (concat name agent-ui-canvas-separator)
             when (and (or (equal canvas name) (string-prefix-p prefix canvas))
                       (buffer-live-p buffer)
                       (with-current-buffer buffer (agent-ui--find-section section)))
             return (list buffer section (and (not (equal canvas name)) (substring canvas (length prefix)))))))

(defun agent-ui-host (name canvas section)
  "Show canvas NAME (a session's: its other canvases, \"NAME / PART\", too)
in SECTION of CANVAS from now on: what's shown in it goes there (see
SECTIONS above), with no buffer or pane of its own.  Its canvases there
already: their components shown in SECTION, in order, and they're closed.
Until SECTION's removed, or `agent-ui-unhost'.  Returns NAME."
  (unless (and (stringp name) (not (string-empty-p name)))
    (agent-ui--fail "a canvas to show in a section: its name, not %s" (agent-ui--show-value name)))
  (let ((host (agent-ui--canvas-buffer canvas nil))
        (prefix (concat name agent-ui-canvas-separator)))
    (with-current-buffer host
      (when (or (equal agent-ui--canvas-name name) (string-prefix-p prefix agent-ui--canvas-name))
        (agent-ui--fail "canvas %s can't be shown in its own section" name))
      (unless (agent-ui--find-section section)
        (agent-ui--fail "canvas %s has no section %s" agent-ui--canvas-name (agent-ui--show-value section))))
    (when (agent-ui--hosted (buffer-local-value 'agent-ui--canvas-name host))
      (agent-ui--fail "canvas %s is shown in another's section: it has none of its own"
                      (buffer-local-value 'agent-ui--canvas-name host)))
    (agent-ui-unhost name)
    (let ((own (seq-filter (lambda (buffer)
                             (let ((other (buffer-local-value 'agent-ui--canvas-name buffer)))
                               (or (equal other name) (string-prefix-p prefix other))))
                           (agent-ui-canvases))))
      (push (cons name (cons host section)) agent-ui--hosts)
      (with-current-buffer host
        (setf (agent-ui--section-hosts (agent-ui--find-section section)) name))
      ;; What they show, into it, by their names: the session's own first.
      (dolist (buffer (sort own (lambda (a _b) (equal (buffer-local-value 'agent-ui--canvas-name a) name))))
        (let ((as (buffer-local-value 'agent-ui--canvas-name buffer)))
          (dolist (key (with-current-buffer buffer (agent-ui--section-keys nil)))
            (with-demoted-errors "Agent UI: %S"
              (agent-ui-show (agent-ui-get key :canvas buffer) :canvas as)))
          (kill-buffer buffer)))
      (agent-ui--run-hook agent-ui--host-handlers 'agent-ui-host-functions name host section)
      name)))

(defun agent-ui-unhost (name &optional keep)
  "Canvas NAME no longer shown in a section of another (`agent-ui-host'):
its components there removed (KEEP: kept, the section's own now, as they
were), its next component on a canvas of its own."
  (when-let* ((host (assoc name agent-ui--hosts)))
    (setq agent-ui--hosts (delq host agent-ui--hosts))
    (let ((buffer (cadr host)))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (when-let* ((section (agent-ui--find-section (cddr host))))
            (setf (agent-ui--section-hosts section) nil)
            (unless keep
              (dolist (key (agent-ui--section-keys (cddr host)))
                (with-current-buffer buffer (agent-ui--remove key))))
            (agent-ui--run-hook agent-ui--changed-handlers 'agent-ui-changed-hook)))))
    name))


(provide 'agent-ui-canvas)

;;; agent-ui-canvas.el ends here
