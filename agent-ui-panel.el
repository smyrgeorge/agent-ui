;;; agent-ui-panel.el --- The panel component  -*- lexical-binding: t; -*-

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

;; Agent UI's panel: components laid out together.
;;
;; CHILDREN, ordinary components (each with its type, its title, its id),
;; laid out as a ROW (side by side, a │ between, each its share of the
;; width: WEIGHTS, equal by default) or a COLUMN (one under another, a
;; blank line between; DIVIDERS, a ─ line across instead), in a BORDER.
;; A row of boxes (each child a panel with its own border) has a blank
;; between them, not a │: each is framed already.
;; Panels nest: rows of columns, columns of rows.  A row too narrow for
;; its children (under MIN-WIDTH each) stacks them.  In the GUI, a row with an
;; image taller than a line among its children (a chart, stats' tiles) is
;; drawn as one SVG, each child's drawing in its column (their buttons not
;; clickable there); other rows, as text, images a line high (a tags
;; component's chips, a pie) in it.  A row with an animated child too (a
;; spinner), as text: its taller images cut in slices a line high, the
;; same images from frame to frame (in one SVG with the spinner, the
;; whole row was rendered again each frame).  A panel showing images in the
;; GUI draws its border's sides and corners, and the │ between a row's
;; children, as SVGs of the font's glyphs cut to their line: the font's
;; reach past it, and made Emacs draw every line of the panel again, its
;; images too, at each change in the window (see A PANEL'S LINES BESIDE
;; IMAGES below).
;;
;;   ╭──────────────────────────────────────╮
;;   │ Build              │ Tests           │
;;   │ ████████░░  8/12   │  lexer  passed  │
;;   ╰──────────────────────────────────────╯
;;
;; A panel with a border and a title has its title in its top border, not
;; over it (its type :framed: CTX's :border-title, see `agent-ui-define'),
;; cut with … when narrow, its children not given it; each nested panel its
;; own.  Without a border, or too narrow for a character of it: over it, as
;; any component's.  Without a title: a plain border.  A canvas's lone panel
;; has its title on its view's bar instead (agent-ui-canvas.el, A LONE
;; PANEL'S TITLE), its border plain.
;;
;;   ╭─ IC alerts: Datadog monitors tagged team:ic, every 2 minutes ───╮

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'agent-ui-progress)
(require 'agent-ui-table)
(autoload 'svg-create "svg")
(autoload 'svg-line "svg")
(autoload 'svg-text "svg")
(require 'agent-ui-core)
(require 'agent-ui-canvas)
(require 'agent-ui-chart)
;; Its frames in a graphical frame: an SVG, drawn as a snapshot's.
(require 'agent-ui-snapshot)

(defcustom agent-ui-panel-depth 6
  "How deep panels may nest."
  :type 'natnum :group 'agent-ui)

;; A panel's size: each child cut at `agent-ui-max-chars' (drawn by
;; `agent-ui-render'), the panel itself not (its frame drawn whole: its
;; bottom border was cut off, the note under it, outside), but its lines
;; past this many characters, a line inside its frame saying how many more.
(defcustom agent-ui-panel-max-chars 200000
  "The most characters a panel's lines may have.
The rest are left out, a line inside its frame saying so."
  :type 'natnum :group 'agent-ui)

(defun agent-ui-panel--cap (lines width)
  "Return LINES, a panel's (each WIDTH columns), cut where they pass the cap.
The cap is `agent-ui-panel-max-chars', a line saying how many more in
their place."
  (let ((total 0) (kept nil) (rest lines))
    (while (and rest (<= (+ total (length (car rest)) 1) agent-ui-panel-max-chars))
      (cl-incf total (1+ (length (car rest))))
      (push (pop rest) kept))
    (if (null rest)
        lines
      (nreverse
       (cons (agent-ui-pad (propertize (agent-ui-truncate (format "… %d lines more" (length rest)) width)
                                       'face 'agent-ui-muted)
                           width)
             kept)))))

(defun agent-ui-panel--children-check (children depth ids)
  "Check CHILDREN (their types, properties, ids: unique, with IDS so far).
DEPTH is how deep they nest; an error says which is wrong.  Returns the
ids seen."
  (when (> depth agent-ui-panel-depth)
    (agent-ui--fail "panel: panels nest %d deep at most" agent-ui-panel-depth))
  (cl-loop for child in children
           for i from 1
           do (unless (agent-ui--plist-p child)
                (agent-ui--fail "panel: child %d must be a component: {\"type\": ..., ...}" i))
           (let ((id (plist-get child :id)))
             (when id
               (unless (and (stringp id) (string-match-p "\\`[A-Za-z0-9_.-]+\\'" id))
                 (agent-ui--fail "panel: child %d's id is letters, digits, -, _ or ." i))
               (when (member id ids)
                 (agent-ui--fail "panel: two children are %s" (agent-ui--show-value id)))
               (push id ids)))
           (condition-case err
               (agent-ui-check (plist-get child :type) child)
             (agent-ui-error
              (agent-ui--fail "panel: child %d (%s): %s" i
                              (or (plist-get child :id) (plist-get child :type)) (agent-ui-error-message err))))
           (when (equal (format "%s" (plist-get child :type)) "panel")
             (setq ids (agent-ui-panel--children-check (plist-get child :children) (1+ depth) ids))))
  ids)

(defun agent-ui-panel--check (props)
  "Check PROPS of a panel (its children, its weights); return PROPS."
  (let ((children (plist-get props :children))
        (weights (plist-get props :weights)))
    (agent-ui-panel--children-check children 1 nil)
    (when (and weights (not (and (= (length weights) (length children))
                                 (cl-every (lambda (w) (and (numberp w) (> w 0))) weights))))
      (agent-ui--fail "panel: weights are a positive number for each child (%d)" (length children))))
  props)

(declare-function image-size "ext:image.c")
;; Only in an Emacs built for graphical frames: called after display-graphic-p.
(declare-function imagep "ext:image.c")

(defun agent-ui-panel--image-size (display)
  "Return the size an image DISPLAY is shown at, in pixels.
DISPLAY is `(image ...)', or a slice of one.  That is (W . H), whole
\(Emacs shows an SVG of 192.8 pixels in 192: counted 192.8, its line came
out a pixel short); nil if it can't be known."
  (pcase display
    (`((slice ,_ ,_ ,w ,h) . ,_) (cons w h))
    (`(image . ,props)
     ;; An SVG's data: its own size, times its :scale if that's a number;
     ;; else the size Emacs shows it at, its :scale counted already (it was
     ;; counted again: an image component's create-image puts :scale default
     ;; in it, a symbol, and the panel failed to draw, "(wrong-type-argument
     ;; number-or-marker-p default)"; a number scaled it twice).
     (let* ((scale (plist-get props :scale))
            (svg (and (eq (plist-get props :type) 'svg) (plist-get props :data)))
            (size (cond ((and svg (or (null scale) (numberp scale)))
                         (when-let* ((own (agent-ui-snapshot--svg-size svg)))
                           (cons (* (car own) (or scale 1)) (* (cdr own) (or scale 1)))))
                        ((and (display-graphic-p) (imagep display)) (image-size display t))
                        (svg (agent-ui-snapshot--svg-size svg)))))
       (and size (cons (floor (car size)) (floor (cdr size))))))))

(defun agent-ui-panel--pixels (line cw)
  "Return how wide LINE is shown, in pixels (CW a column's).
Its images' widths, a filler's (a space of a given width), CW a column
for the rest; nil if an image's width can't be known."
  (let ((pos 0) (pixels 0))
    (while (and pixels (< pos (length line)))
      (let* ((next (or (next-single-property-change pos 'display line) (length line)))
             (display (get-text-property pos 'display line)))
        (setq pixels
              (pcase display
                ((or `(image . ,_) `((slice . ,_) . ,_))
                 (let ((size (agent-ui-panel--image-size display)))
                   (and size (+ pixels (car size)))))
                (`(space :width (,width)) (+ pixels width))
                (_ (+ pixels (* cw (string-width line pos next))))))
        (setq pos next)))
    pixels))

(defun agent-ui-panel--line (line width ctx)
  "Return LINE padded (or cut) to WIDTH columns.
CTX is the drawing's context.  A line with an image: padded after it,
a space as wide as the image leaves of its last column (shown so; a
snapshot counts it in the image's columns), then spaces; kept as it is
if wider, or its width unknown."
  (if (not (agent-ui-panel--image-p line))
      (agent-ui-pad line width)
    (let* ((cw (or (plist-get ctx :char-width) 8))
           (pixels (agent-ui-panel--pixels line cw)))
      (if (or (null pixels) (> pixels (* width cw)))
          line
        (let* ((columns (ceiling pixels cw))
               ;; Down: rounded up, a fraction of a pixel past its room, it
               ;; was taken for wider (its right side left out).
               (filler (floor (- (* columns cw) pixels))))
          (concat line
                  (if (> filler 0) (propertize " " 'display `(space :width (,filler))) "")
                  (make-string (- width columns) ?\s)))))))

(defun agent-ui-panel--lines (text width ctx)
  "Return TEXT's lines padded (or cut) to WIDTH columns, in CTX.
Each as `agent-ui-panel--line' pads it.  In an animation's frames
\(`agent-ui--memo'), a line marked as drawn the same (`agent-ui-same':
a nested panel's line it drew as last frame, beside its animated child)
is padded as last frame, the very same line: the panel around it frames
it as then (`agent-ui-panel--kept'), and the canvas doesn't compare it
again.  Padded anew, every line of a nested panel was framed and compared
anew each frame by the panel around it."
  (let ((kept (agent-ui-panel--kept-table ctx (list :padded width))))
    (mapcar (lambda (line)
              (if-let* (((and kept (> (length line) 0)))
                        (mark (get-text-property 0 'agent-ui-same line))
                        ((eq mark (get-text-property (1- (length line)) 'agent-ui-same line))))
                  ;; As long as then: the same line (`agent-ui--same-mark-p').
                  (let ((last (gethash mark kept)))
                    (cdr (if (and last (= (car last) (length line)))
                             last
                           (puthash mark (cons (length line) (agent-ui-panel--line line width ctx)) kept))))
                (agent-ui-panel--line line width ctx)))
            (split-string text "\n"))))

(defun agent-ui-panel--child (child ctx width)
  "Return CHILD drawn at WIDTH, its key in its context CTX.
Its own buttons: in its panel's section, if it's in one; its text marked
as its (`agent-ui-child'), where a deeper child hasn't marked it.  A
child whose type isn't animated: in an animation's frames, as last drawn
\(`agent-ui-memo')."
  (let* ((ctx (plist-put (plist-put (copy-sequence ctx) :width width)
                         :id (if (plist-get child :id)
                                 (agent-ui--key (plist-get child :id)
                                                (agent-ui-key-section (plist-get ctx :id)))
                               (plist-get ctx :id))))
         (draw (lambda ()
                 (let ((text (copy-sequence (agent-ui-render child ctx))))
                   (when-let* ((id (plist-get child :id)))
                     (let ((pos 0))
                       (while (< pos (length text))
                         (let ((next (or (next-single-property-change pos 'agent-ui-child text) (length text))))
                           (unless (get-text-property pos 'agent-ui-child text)
                             (put-text-property pos next 'agent-ui-child id text))
                           (setq pos next)))))
                   text))))
    (if (agent-ui-animated-p child)
        (funcall draw)
      (agent-ui-memo child ctx draw))))

(defun agent-ui-panel--child-lines (child ctx width)
  "Return CHILD drawn at WIDTH in CTX, its lines padded to it.
As `agent-ui-panel--child' draws it, cut in lines by
`agent-ui-panel--lines'.  A child not animated: in an animation's frames,
its lines as last made (`agent-ui-memo'), not padded again each frame (a
table of 500 rows beside a spinner)."
  (let ((lines (lambda () (agent-ui-panel--lines (agent-ui-panel--child child ctx width) width ctx))))
    (if (agent-ui-animated-p child)
        (funcall lines)
      (agent-ui-memo (list :lines child) (plist-put (copy-sequence ctx) :width width) lines))))

(defun agent-ui-panel--row-child (child ctx width)
  "Return CHILD of a GUI row drawn at WIDTH in CTX, and what it shows.
A plist: :text its drawing (`agent-ui-panel--child'), :image whether
it has images (`agent-ui-panel--image-p'), :inline whether they're
all inline (`agent-ui-panel--inline-p'), :shows whether it shows one
\(`agent-ui-panel--shows-image-p').  For example, a pie's:
\(:text \"◑ 7/12\" :image t :inline t :shows t).  A child not animated:
in an animation's frames, as last made (`agent-ui-memo'), its text not
copied, cut in lines and scanned again each frame (a table beside a
progress bar)."
  (let ((made (lambda ()
                (let* ((text (agent-ui-panel--child child ctx width))
                       (image (and (agent-ui-panel--image-p text) t)))
                  (list :text text :image image
                        :inline (or (not image) (agent-ui-panel--inline-p text width ctx))
                        :shows (and image (agent-ui-panel--shows-image-p text)))))))
    (if (agent-ui-animated-p child)
        (funcall made)
      (agent-ui-memo (list :row child) (plist-put (copy-sequence ctx) :width width) made))))

(defun agent-ui-panel--line-height (line)
  "Return the height LINE is shown at, in pixels, if an image in it says.
Its tallest's; nil if none can be known."
  (let ((pos 0) (height nil))
    (while (< pos (length line))
      (let ((next (or (next-single-property-change pos 'display line) (length line)))
            (size (agent-ui-panel--image-size (get-text-property pos 'display line))))
        (when size (setq height (max (or height 0) (cdr size))))
        (setq pos next)))
    height))

(defun agent-ui-panel--sliced (line ctx)
  "Return LINE as text-line-high lines, if an SVG in it is taller.
Cut into slices, one a line, the image padded (transparent) to whole
lines, itself in their middle (CTX is the drawing's context); on the
first, what's beside it, on the others its blanks.
A bordered panel's sides then are a line high on every line (beside a
taller line, they had gaps), drawn alike (`agent-ui-panel--art').  LINE
alone if it has none, or more than one, or another kind."
  (let* ((lh (plist-get ctx :line-height))
         (tall (let ((pos 0) (found nil))
                 (while (< pos (length line))
                   (let* ((next (or (next-single-property-change pos 'display line) (length line)))
                          (display (get-text-property pos 'display line))
                          (size (and (eq (car-safe display) 'image) (agent-ui-panel--image-size display))))
                     (when (and size (> (cdr size) lh)) (push (list pos next display size) found))
                     (setq pos next)))
                 found)))
    (pcase tall
      (`((,start ,end (image . ,props) (,w . ,h)))
       (if (not (and (eq (plist-get props :type) 'svg) (plist-get props :data)
                     (memql (or (plist-get props :scale) 1) '(1 1.0))))
           (list line)
         (let* ((rows (ceiling h lh))
                (padded (agent-ui-image
                         (create-image (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\"><g transform=\"translate(0 %d)\">%s</g></svg>"
                                               w (* rows lh) (/ (- (* rows lh) h) 2) (plist-get props :data))
                                       'svg t :scale 1 :ascent 'center)))
                (before (substring line 0 start))
                (after (substring line end))
                (text (substring-no-properties line start end)))
           (cl-loop for k below rows
                    collect (concat (if (= k 0) before (make-string (string-width before) ?\s))
                                    (propertize text 'display (list (list 'slice 0 (* k lh) w lh) padded))
                                    ;; What's after it: as it is if blank (a
                                    ;; filler to its column's end, spaces).
                                    (if (or (= k 0) (string-blank-p (substring-no-properties after)))
                                        after
                                      (make-string (string-width after) ?\s)))))))
      (_ (list line)))))

(defun agent-ui-panel--line-high-p (line width ctx)
  "Whether LINE, in CTX, is a line high and no wider than WIDTH columns.
Its images' sizes known, each a line high at most (a slice of a taller
one too)."
  (or (not (agent-ui-panel--image-p line))
      (let ((pixels (agent-ui-panel--pixels line (plist-get ctx :char-width))))
        (and pixels (<= pixels (* width (plist-get ctx :char-width)))
             (<= (or (agent-ui-panel--line-height line) 0) (plist-get ctx :line-height))))))

(defun agent-ui-panel--stripes (text width ctx)
  "Return TEXT, a row's child drawn at WIDTH, as lines a line high each.
For a row beside an animated child, drawn as text, not one SVG (see
`agent-ui-panel--draw'): each line padded to WIDTH columns
\(`agent-ui-panel--lines'), one with an SVG taller than a line cut in
slices (`agent-ui-panel--sliced').  If a line still isn't a line high (two
such images on it, a scaled one, wider than WIDTH): TEXT drawn as one SVG,
as the row would draw it (`agent-ui-snapshot-svg', its padding cut off),
in slices.  CTX is the drawing's context."
  (let* ((cw (plist-get ctx :char-width))
         (lh (plist-get ctx :line-height))
         (lines (agent-ui-panel--lines
                 (mapconcat #'identity (mapcan (lambda (line) (agent-ui-panel--sliced line ctx))
                                               (split-string text "\n"))
                            "\n")
                 width ctx)))
    (if (cl-every (lambda (line) (agent-ui-panel--line-high-p line width ctx)) lines)
        lines
      (let* ((svg (agent-ui-snapshot-svg (string-join (agent-ui-panel--lines text width ctx) "\n")
                                         (plist-put (plist-put (copy-sequence ctx) :width width) :transparent t)))
             (rows (max 1 (ceiling (- (cdr (agent-ui-snapshot--svg-size svg)) (* 2 cw)) lh)))
             (image (agent-ui-image
                     (create-image (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\"><g transform=\"translate(%d %d)\">%s</g></svg>"
                                           (* width cw) (* rows lh) (- cw) (- cw) svg)
                                   'svg t :scale 1 :ascent 'center))))
        (cl-loop for k below rows
                 collect (propertize (make-string width ?\s)
                                     'display (list (list 'slice 0 (* k lh) (* width cw) lh) image)))))))

(defun agent-ui-panel--child-stripes (child text width ctx)
  "Return CHILD's TEXT, drawn at WIDTH in CTX, as `agent-ui-panel--stripes'.
A child not animated: in an animation's frames, as last made
\(`agent-ui-memo'), its images the very same: not made, nor rendered by
Emacs, again each frame."
  (if (agent-ui-animated-p child)
      (agent-ui-panel--stripes text width ctx)
    (agent-ui-memo (list :stripes child) (plist-put (copy-sequence ctx) :width width)
                   (lambda () (agent-ui-panel--stripes text width ctx)))))

(defvar agent-ui-panel--sides (agent-ui--cache 32)
  "Parts of borders drawn as SVG (`agent-ui-panel--side'), by what they are.
The same few on every line of every frame: made once.")

(defun agent-ui-panel--side (text height ctx)
  "Return TEXT, a part of the border, HEIGHT pixels tall, as an SVG.
TEXT is a side (\"│ \", \" │\"), the line between a row's children
\(\" │ \") or a corner (\"╭\", \"╮\", \"╰\", \"╯\").  The font's own glyph, as
the text draws it, in its line: stretched to HEIGHT beside a taller image
\(a character is a line's height: the border had gaps), as thick as the
others; a line where the font isn't known.  A line high: cut to it (its
ink past its line made Emacs draw the lines around it again, images
included, at every change in the window; see `agent-ui-panel--art').  CTX
is the drawing's context."
  (let ((cw (plist-get ctx :char-width))
        (lh (plist-get ctx :line-height))
        (size (plist-get ctx :font-size))
        (ascent (plist-get ctx :font-ascent))
        (color (agent-ui-color 'agent-ui-muted))
        (family (agent-ui-svg-font))
        (height (round height)))
    (agent-ui--cached
     agent-ui-panel--sides
     (list text height cw lh size ascent color family agent-ui-svg-font-weight)
     (lambda ()
       (let* ((at (string-match "[│╭╮╰╯]" text))
              (glyph (substring text at (1+ at)))
              (svg (svg-create (* cw (string-width text)) height)))
         (if (and size ascent)
             (svg-text svg glyph :x (* cw at) :y ascent :font-size size :font-family family
                       :font-weight agent-ui-svg-font-weight
                       :fill color :transform (format "scale(1 %.4f)" (/ height (float lh))))
           (svg-line svg (+ (* cw at) (/ cw 2.0)) 0 (+ (* cw at) (/ cw 2.0)) height
                     :stroke color :stroke-width 1))
         (propertize text 'face 'agent-ui-muted 'display (agent-ui-svg-image svg)))))))

(defun agent-ui-panel--shows-image-p (text)
  "Whether TEXT shows an image, or a slice of one.
Not a space's width, a glyph's height (`agent-ui-even-glyphs'), as
`agent-ui-panel--image-p' counts them."
  (let ((pos 0) (found nil))
    (while (and (not found)
                (setq pos (text-property-not-all pos (length text) 'display nil text)))
      (let ((display (get-text-property pos 'display text)))
        (setq found (or (eq (car-safe display) 'image)
                        (and (consp (car-safe display))
                             (seq-some (lambda (spec) (eq (car-safe spec) 'image)) display)))
              pos (or (next-single-property-change pos 'display text) (length text)))))
    found))

;; A PANEL'S LINES BESIDE IMAGES.  A font's box-drawing glyphs reach past their
;; line (JetBrains Mono's │: 2 pixels above and below it, ╭ below, ╰ above), to
;; join the next.  Emacs then draws again, at each change in the window (a
;; spinner's frame), every line such a glyph reaches into, all of it (dispnew.c,
;; redraw_overlapped_rows): in a panel, every line, a chart's slices too, each
;; about a millisecond (the whole chart drawn, clipped to the slice): a jobs
;; panel's frame took 15 ms.  In a panel showing images in the GUI, its border's
;; sides and corners and the │ between a row's children are SVGs of those
;; glyphs, cut to their line (`agent-ui-panel--side'): all of them, as they're
;; drawn alike (the font's beside SVGs weren't quite in line).

(defun agent-ui-panel--art (text ctx)
  "Return TEXT, a part of a panel's border, as drawn beside images in CTX.
An SVG a line high (`agent-ui-panel--side'), where the font is known;
else TEXT, muted."
  (if (and (agent-ui--gui-p ctx) (plist-get ctx :font-size) (plist-get ctx :font-ascent))
      (agent-ui-panel--side text (plist-get ctx :line-height) ctx)
    (propertize text 'face 'agent-ui-muted)))

(defun agent-ui-panel--image-p (text)
  "Whether TEXT shows an image somewhere (a chart's, stats' tiles...)."
  (text-property-not-all 0 (length text) 'display nil text))

(defun agent-ui-panel--inline-p (text width ctx)
  "Whether TEXT's images are inline, in context CTX.
Each a line high at most (a chip, a pie), its width known, its line no
wider than WIDTH columns (a line of text is cut to them); then a row's
text can hold it, its buttons kept (one SVG for the row, they weren't
clickable).  Not for a chart, a graph, an image taller than a line, nor
their slices."
  (let ((cw (plist-get ctx :char-width))
        (lh (plist-get ctx :line-height)))
    (and cw lh
         (cl-every
          (lambda (line)
            (and (let ((pos 0) (ok t))
                   (while (and ok (< pos (length line)))
                     (let ((next (or (next-single-property-change pos 'display line) (length line)))
                           (display (get-text-property pos 'display line)))
                       (setq ok (pcase display
                                  ('nil t)
                                  (`(space . ,_) t)
                                  (`(image . ,_)
                                   (let ((size (agent-ui-panel--image-size display)))
                                     (and size (<= (cdr size) lh))))
                                  (_ nil))
                             pos next)))
                   ok)
                 (or (not (agent-ui-panel--image-p line))
                     (let ((pixels (agent-ui-panel--pixels line cw)))
                       (and pixels (<= pixels (* width cw)))))))
          (split-string text "\n")))))

(defun agent-ui-panel--trim-right (line)
  "Return LINE without its trailing spaces, but those showing something.
An image is a space with a display property: a row's SVG, an image
component's."
  (let ((end (length line)))
    (while (and (> end 0)
                (eq (aref line (1- end)) ?\s)
                (not (get-text-property (1- end) 'display line)))
      (setq end (1- end)))
    (substring line 0 end)))

(defun agent-ui-panel--svg-row (texts widths ctx border &optional boxes)
  "Return TEXTS, a row's children drawn for the GUI at WIDTHS, as one SVG image.
A string showing it: each child its column (its SVG nested; its text as
SVG text: `agent-ui-snapshot-svg', with no background of its own: the
buffer's shows, not a block of the theme's), a line between them (none if
BOXES: a blank), the border's sides if BORDER.  CTX is the drawing's
context.  Nil if `agent-ui-snapshot-svg' isn't there."
  (when (fboundp 'agent-ui-snapshot-svg)
    (let* ((cw (plist-get ctx :char-width))
           (lh (plist-get ctx :line-height))
           (left (if border 2 0))
           ;; Each child's text fitted to its column first (a long title
           ;; ran across the line between them, or over the border).
           (svgs (cl-mapcar (lambda (text w)
                              (agent-ui-snapshot-svg (string-join (agent-ui-panel--lines text w ctx) "\n")
                                                     (plist-put (plist-put (copy-sequence ctx) :width w)
                                                                :transparent t)))
                            texts widths))
           (heights (mapcar (lambda (svg) (if (string-match "height=\"\\([0-9.]+\\)\"" svg)
                                              (string-to-number (match-string 1 svg)) lh))
                            svgs))
           (height (round (apply #'max heights)))
           (width (* cw (plist-get ctx :width)))
           (muted (agent-ui-chart--color 'agent-ui-muted))
           (x left)
           (parts nil))
      (cl-loop for svg in svgs
               for w in widths
               for i from 0
               do (progn
                    ;; Its text where it'd be: past the snapshot's padding (a cell).
                    (push (replace-regexp-in-string
                           "\\`<svg xmlns=\"http://www.w3.org/2000/svg\" "
                           (format "<svg x=\"%d\" y=\"0\" " (* cw (1- x))) svg t t)
                          parts)
                    (setq x (+ x w))
                    (when (< i (1- (length widths)))
                      (unless boxes
                        (push (format "<line x1=\"%.1f\" y1=\"0\" x2=\"%.1f\" y2=\"%d\" stroke=\"%s\"/>"
                                      (* cw (+ x 1.5)) (* cw (+ x 1.5)) height muted)
                              parts))
                      (setq x (+ x 3)))))
      (when border
        (dolist (side (list (* 0.5 cw) (- width (* 0.5 cw))))
          (push (format "<line x1=\"%.1f\" y1=\"0\" x2=\"%.1f\" y2=\"%d\" stroke=\"%s\"/>" side side height muted)
                parts)))
      (propertize " " 'display
                  (agent-ui-image
                   (create-image (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\">%s</svg>"
                                         width height (string-join (nreverse parts)))
                                 'svg t :scale 1 :ascent 'center))))))

(defun agent-ui-panel--top (width title)
  "Return a panel's top border, WIDTH columns, TITLE in it.
Cut with … to fit; nil or no room for a character of it: none."
  (let ((edge (lambda (s) (propertize s 'face 'agent-ui-muted)))
        ;; ╭─ TITLE ─╮: 6 columns around it.
        (room (- width 6)))
    (if (or (not (stringp title)) (string-blank-p title) (< room 1))
        (funcall edge (concat "╭" (make-string (- width 2) ?─) "╮"))
      (let ((text (agent-ui-truncate title room)))
        (concat (funcall edge "╭─ ")
                (propertize text 'face 'agent-ui-title)
                (funcall edge (concat " " (make-string (- width 5 (string-width text)) ?─) "╮")))))))

(defun agent-ui-panel--framed (component ctx)
  "Whether panel COMPONENT, as given, has its title in its border in CTX.
A border (not false), at a width with room for a character of a title in
it (see `agent-ui-panel--top')."
  (and (not (and (plist-member component :border)
                 (memq (plist-get component :border) '(nil :false))))
       (>= (or (plist-get ctx :width) 0) 7)))

(defun agent-ui-panel--boxes-p (children widths)
  "Whether CHILDREN, a row's at WIDTHS, are boxes: each a panel with a border.
A border not false, drawn (6 columns or more): each child framed already,
the row has a blank between them, not a │."
  (cl-every (lambda (child width)
              (and (equal (format "%s" (plist-get child :type)) "panel")
                   (not (and (plist-member child :border)
                             (memq (plist-get child :border) '(nil :false))))
                   (>= width 6)))
            children widths))

(defun agent-ui-panel--kept-table (ctx key)
  "Return what a panel drawn in CTX made of its lines, kept in a frame.
In an animation's frames (`agent-ui--memo'), a table by the line itself
\(`eq', weak: a line gone, its entry too), the same from frame to frame
for KEY and CTX (its :tick aside); nil otherwise."
  (when-let* ((memo agent-ui--memo))
    (let ((key (list :panel-lines key (cl-loop for (k v) on ctx by #'cddr
                                               unless (eq k :tick) append (list k v)))))
      (or (gethash key memo)
          (puthash key (make-hash-table :test #'eq :weakness 'key) memo)))))

(defun agent-ui-panel--kept (fn ctx key &optional same)
  "FN, of a line of a panel drawn in CTX, its results kept in a frame.
In an animation's frames (`agent-ui--memo'), a line given again (the
same string: a child not animated is drawn as last time, its lines too,
see `agent-ui-panel--child-lines') gets what FN returned for it then,
not made again each frame (a table's 500 rows beside a spinner framed,
a chart cut in slices).  KEY: what else FN's result depends on.  SAME:
FN's results are lines of the panel's drawing, marked as drawn the same
\(`agent-ui-same').  FN itself otherwise."
  (if-let* ((kept (agent-ui-panel--kept-table ctx key)))
      (lambda (line)
        (or (gethash line kept)
            (puthash line (if same (agent-ui-same (funcall fn line)) (funcall fn line)) kept)))
    fn))

(defun agent-ui-panel--row-lines (columns widths between ctx key)
  "Return a row's lines: its COLUMNS side by side, BETWEEN between them.
COLUMNS are its children's lines, each padded to its width in WIDTHS, a
blank where one has no more.  In an animation's frames
\(`agent-ui--memo'), a line of the very same children's lines as last
frame's (children not animated, their lines as last made: see
`agent-ui-panel--child-lines') is last frame's line, the very same, so
it's framed as then (`agent-ui-panel--kept') and the canvas doesn't
compare it again.  Joined anew, every line of a row beside a progress
bar was framed and compared anew each frame.  KEY: what else a line
depends on, with CTX.  For example, COLUMNS ((\"a\" \"b\") (\"c\")) at
WIDTHS (1 1), \" │ \" between: (\"a │ c\" \"b │  \")."
  (let ((kept (agent-ui-panel--kept-table ctx (cons :row key)))
        (lines nil))
    (while (seq-some #'identity columns)
      (let* ((parts (mapcar #'car columns))
             ;; Which line it is: its first child's line there.
             (at (seq-find #'identity parts))
             (last (and kept (gethash at kept))))
        (push (if (and last (cl-every #'eq (car last) parts))
                  (cdr last)
                (let ((line (mapconcat #'identity
                                       (cl-mapcar (lambda (part w) (or part (make-string w ?\s))) parts widths)
                                       between)))
                  (when kept
                    (puthash at (cons parts line) kept))
                  line))
              lines)
        (setq columns (mapcar #'cdr columns))))
    (nreverse lines)))

(defun agent-ui-panel--draw (props ctx)
  "Draw a panel of PROPS in context CTX: its children, framed if bordered."
  (let* ((children (plist-get props :children))
         (width (max 1 (plist-get ctx :width)))
         (title (plist-get ctx :border-title))
         ;; Its title its own: not its children's (nested panels).
         (ctx (if title (plist-put (copy-sequence ctx) :border-title nil) ctx))
         ;; A border where there's room for it and a column inside; no
         ;; child at 0 columns or less (they broke, or hung wrapping).
         (border (and (plist-get props :border) (>= width 6)))
         (inner (if border (- width 4) width))
         (n (length children))
         (weights (or (plist-get props :weights) (make-list n 1)))
         (total (float (apply #'+ weights)))
         (room (- inner (* 3 (max 0 (1- n)))))
         (widths (when children
                   (let ((ws (mapcar (lambda (w) (max 1 (floor (* room (/ w total))))) weights)))
                     ;; What rounding left over, to the last.
                     (append (butlast ws) (list (+ (car (last ws)) (- room (apply #'+ ws))))))))
         (row-image nil)
         (row (and (eq (plist-get props :layout) 'row) (> n 1)
                   (cl-every (lambda (w) (>= w (max 1 (plist-get props :min-width)))) widths)))
         ;; Boxes side by side: a blank between them, not a │.
         (boxes (and row (agent-ui-panel--boxes-p children widths)))
         ;; In the GUI, a row's children drawn for it, and what they show:
         ;; images among them, inline ones only (chips, pies) or not.
         (drawn (and row children (plist-get ctx :graphic)
                     (cl-mapcar (lambda (child w) (agent-ui-panel--row-child child ctx w)) children widths)))
         (texts (mapcar (lambda (child) (plist-get child :text)) drawn))
         (images (seq-some (lambda (child) (plist-get child :image)) drawn))
         (inline (and images (cl-every (lambda (child) (plist-get child :inline)) drawn)))
         ;; An animated child (a spinner) beside a chart: not one SVG with
         ;; it, which each frame made anew, the chart's too (librsvg's
         ;; render of the whole row every 0.15 s, the image cache growing
         ;; by 50 MB a second): text, the chart's image cut in lines, the
         ;; same image each frame.
         (stripes (and images (not inline) (agent-ui--gui-p ctx) (seq-some #'agent-ui-animated-p children)))
         (body
          (cond
           ;; As wide as the inside: its right border in line with the frame.
           ((null children) (list (propertize (agent-ui-pad "no components" inner) 'face 'agent-ui-muted)))
           ((and images (not inline) (not stripes)
                 ;; Side by side with an image taller than a line among them
                 ;; (a chart): one SVG (its children's buttons, then, not
                 ;; clickable).
                 (setq row-image (agent-ui-panel--svg-row texts widths ctx border boxes)))
            (list row-image))
           (row
            ;; Side by side, as text: line by line, each child its width; in
            ;; the GUI with inline images (chips), as drawn for it, each line
            ;; padded to its column's pixels; beside an animated child, its
            ;; taller images cut in lines.
            (let* ((text-ctx (plist-put (copy-sequence ctx) :graphic nil))
                   (columns (cond
                             (stripes
                              (cl-mapcar (lambda (child text w) (agent-ui-panel--child-stripes child text w ctx))
                                         children texts widths))
                             (inline
                              ;; A child not animated: its lines as last made.
                              (cl-mapcar (lambda (child text w)
                                           (if (agent-ui-animated-p child)
                                               (agent-ui-panel--lines text w ctx)
                                             (agent-ui-panel--child-lines child ctx w)))
                                         children texts widths))
                             (t
                              (cl-mapcar (lambda (child w) (agent-ui-panel--child-lines child text-ctx w))
                                         children widths))))
                   ;; Beside images, cut to its line (`agent-ui-panel--art').
                   (art (and (not boxes) (or stripes inline)
                             (seq-some (lambda (child) (plist-get child :shows)) drawn)))
                   (between (cond (boxes "   ")
                                  (art (agent-ui-panel--art " │ " ctx))
                                  (t (propertize " │ " 'face 'agent-ui-muted)))))
              (agent-ui-panel--row-lines columns widths between ctx (list widths boxes art))))
           (t
            ;; One under another, a blank line between; with dividers, a
            ;; muted line across.
            (let ((between (if (plist-get props :dividers)
                               (propertize (make-string inner ?─) 'face 'agent-ui-muted)
                             (make-string inner ?\s))))
              (cdr (apply #'append
                          (mapcar (lambda (child) (cons between
                                                        (agent-ui-panel--child-lines child ctx inner)))
                                  children))))))))
    (setq body (agent-ui-panel--cap body inner))
    ;; In the GUI, a bordered line taller than a text line: cut in lines,
    ;; in a frame the same slices for the same line (a chart's whole SVG
    ;; was copied into a new one, its slices framed and compared anew).
    (when (and border (plist-get ctx :graphic) (plist-get ctx :char-width) (plist-get ctx :line-height))
      (let ((sliced (agent-ui-panel--kept (lambda (line) (agent-ui-panel--sliced line ctx)) ctx :sliced)))
        (setq body (mapcan (lambda (line)
                             (if (and (stringp line) (not (eq line row-image)) (agent-ui-panel--image-p line))
                                 ;; A copy: `mapcan' joins the lists in place.
                                 (copy-sequence (funcall sliced line))
                               (list line)))
                           body))))
    (if (not border)
        (mapconcat (agent-ui-panel--kept #'agent-ui-panel--trim-right ctx inner t) body "\n")
      (let* ((art (and (agent-ui--gui-p ctx) (seq-some #'agent-ui-panel--shows-image-p body)))
             ;; Beside images, cut to their line (`agent-ui-panel--art').
             (edge (if art
                       (lambda (s) (agent-ui-panel--art s ctx))
                     (lambda (s) (propertize s 'face 'agent-ui-muted))))
             (top (agent-ui-panel--top width title))
             (left (funcall edge "│ "))
             (right (funcall edge " │")))
        ;; One join, its top and bottom borders in it (joined again, its
        ;; whole text was copied twice).
        (mapconcat
         #'identity
         (append
          (list (if art (concat (funcall edge "╭") (substring top 1 -1) (funcall edge "╮")) top))
          (mapcar (agent-ui-panel--kept
                   (lambda (line)
                     (cond
                      ;; A row as one SVG: its sides drawn in it.
                      ((eq line row-image) line)
                      ;; Wider than its room (an image): its right side left out.
                      ((and (agent-ui-panel--image-p line)
                            (let ((pixels (agent-ui-panel--pixels line (or (plist-get ctx :char-width) 8))))
                              (or (null pixels) (> pixels (* inner (or (plist-get ctx :char-width) 8))))))
                       (concat left line))
                      ;; Taller than a line (an image): its sides as tall.
                      ((let ((height (and (plist-get ctx :graphic) (plist-get ctx :char-width)
                                          (agent-ui-panel--image-p line)
                                          (agent-ui-panel--line-height line))))
                         (and height (> height (or (plist-get ctx :line-height) 16))
                              (concat (agent-ui-panel--side "│ " height ctx) line
                                      (agent-ui-panel--side " │" height ctx)))))
                      (t
                       (concat left line right))))
                   ctx (list inner row-image art) t)
                  body)
          (list (concat (funcall edge "╰") (propertize (make-string (- width 2) ?─) 'face 'agent-ui-muted)
                        (funcall edge "╯"))))
         "\n")))))

(agent-ui-define panel
  "Components laid out together, as a row or a column, in a border.
CHILDREN, ordinary components (each its type, title, id), as a ROW (side by
side, each its share of the width, WEIGHTS equal by default; a │ between
them, a blank between boxes: panels with their own border) or a COLUMN
\(DIVIDERS: a line across between them), in a BORDER, its title in its top
border.  Panels nest (rows of columns, columns of rows).  A row too narrow
\(under MIN-WIDTH a child) stacks its children.  In a row with a chart or an
image (in the GUI), the row is one SVG: its children's buttons aren't
clickable there (chips, a line high, stay text)."
  :props ((children list "The components: {\"type\": ..., \"id\": ..., ...}")
          (layout (choice row column) "Side by side (row) or one under another (column)" :default column)
          (weights list "Each child's share of a row's width (default: equal)")
          (border boolean "A border around it" :default t)
          (dividers boolean "A line across between its children, one under another" :default nil)
          (min-width integer "The narrowest a child of a row may be before it stacks" :default 24))
  :example (:title "Release" :layout "row"
            :children ((:id "build" :type "progress" :title "Build" :value 8 :max 12)
                       (:id "tests" :type "table" :title "Tests" :columns ("Test" "Result")
                            :rows (("lexer" "passed") ("parser" "failed")))))
  :animated (lambda (props) (seq-some #'agent-ui-animated-p (plist-get props :children)))
  :check #'agent-ui-panel--check
  :whole t
  :framed #'agent-ui-panel--framed
  :text #'agent-ui-panel--draw)


(provide 'agent-ui-panel)

;;; agent-ui-panel.el ends here
