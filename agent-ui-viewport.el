;;; agent-ui-viewport.el --- A drawing to move and zoom  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S. <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-6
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

;; A viewport: a large SVG drawing (a graph's) seen through an image of a
;; fixed size, its visible part moved and zoomed.  It starts fitted, all of
;; the drawing in it.  A drag moves it; a pinch, Ctrl+wheel or Cmd+wheel
;; zooms at the pointer (macOS can keep Ctrl+wheel, to zoom the screen); a
;; plain wheel scrolls the window, as anywhere.  With point on it, + and -
;; zoom, 0 fits, h j k l move; one of those with nothing more to show its
;; way is what it is elsewhere (j goes on to the next line).  In its corner,
;; buttons to click.
;;
;; The drawing is printed once.  A step only changes the viewBox of the SVG
;; around it, and the image shown: nothing of the buffer's text, nor of the
;; component, changes.  A step of a graph 2650 by 800 pixels, seen in 1240
;; by 700, takes about 40 ms, most of it librsvg's.  Steps coming faster are gathered.
;;
;; Where each one is, is kept in its buffer by its id: drawn again (its
;; component updated, its window resized), it stays there.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-ui-chart)
(autoload 'svg-create "svg")
(autoload 'svg-rectangle "svg")

(defconst agent-ui-viewport--max-scale 4.0
  "The most a drawing is zoomed, 1.0 its own size.
The least: all of it in its viewport.")

(defconst agent-ui-viewport--zoom-step 1.25
  "What + and - zoom by, and the buttons.")

(defconst agent-ui-viewport--move-step 0.2
  "What h j k l move by, a share of the viewport's width or height.")

(defconst agent-ui-viewport--slack 3
  "How far the mouse moves, pressed, before it's a drag, in pixels.")

(defconst agent-ui-viewport--kept-images 12
  "How many images a viewport showed are kept before they're flushed.
Each is about 4 MB; flushing any draws its whole frame again (Bug#6426),
so not one at each step.")

(cl-defstruct (agent-ui-viewport (:constructor agent-ui-viewport--make) (:copier nil))
  "A drawing's viewport, on its text as the property `agent-ui-viewport'.
ID: its component's.  DRAWING: its SVG, printed, DRAWN-WIDTH by
DRAWN-HEIGHT pixels.  WIDTH and HEIGHT: the viewport's.  SPOTS: what a
click in the drawing does, as `agent-ui-viewport-text' has them, in its
own pixels.  BUTTONS: those of its corner after the zoom's, ((LABEL HELP
ACTION)...).  CTX: what it's drawn in.  VIEW: (SCALE X . Y), the point of
the drawing in its middle; nil, fitted."
  id drawing drawn-width drawn-height width height spots buttons ctx view)

(defvar-local agent-ui-viewport--views nil
  "Where each viewport of this buffer is: its id to its view, a table.")

(defvar-local agent-ui-viewport--pinched nil
  "The scale of the viewport pinched as the pinch began.
Its events' scales are from there.")

(defvar agent-ui-viewport-map) ; made last, of the commands below

(defvar agent-ui-viewport--dragging nil
  "Non-nil while a drawing is dragged: its hint isn't worked out.")

(defvar agent-ui-viewport--replaced nil
  "Images of viewports no longer shown, not flushed yet.")

(defvar-local agent-ui-viewport--timer nil
  "The timer that shows a viewport's last step, others still coming.")

;; ====== WHERE IT IS ======

(defun agent-ui-viewport--bar-height (viewport)
  "How high VIEWPORT's buttons are, in pixels."
  (round (* 1.3 (plist-get (agent-ui-viewport-ctx viewport) :line-height))))

(defun agent-ui-viewport--fit-scale (viewport)
  "The scale at which all of VIEWPORT's drawing is in it, 1.0 at most.
Clear of the buttons in its corner, unless it's too low for that."
  (let* ((height (agent-ui-viewport-height viewport))
         (bar (+ 12 (agent-ui-viewport--bar-height viewport))))
    (min 1.0
         (/ (- (agent-ui-viewport-width viewport) 8.0) (max 1 (agent-ui-viewport-drawn-width viewport)))
         (/ (float (if (> height (* 6 bar)) (- height (* 2 bar)) height))
            (max 1 (agent-ui-viewport-drawn-height viewport))))))

(defun agent-ui-viewport--scale (viewport)
  "VIEWPORT's scale: at least what fits (it may have grown since)."
  (max (agent-ui-viewport--fit-scale viewport) (or (car (agent-ui-viewport-view viewport)) 0)))

(defun agent-ui-viewport--box (viewport)
  "The part of VIEWPORT's drawing seen: (X Y WIDTH HEIGHT), in its pixels."
  (pcase-let* ((scale (agent-ui-viewport--scale viewport))
               (`(,_ ,x . ,y) (or (agent-ui-viewport-view viewport)
                                  `(nil ,(/ (agent-ui-viewport-drawn-width viewport) 2.0)
                                        . ,(/ (agent-ui-viewport-drawn-height viewport) 2.0))))
               ;; What was there may be gone, the drawing smaller since.
               (x (min x (agent-ui-viewport-drawn-width viewport)))
               (y (min y (agent-ui-viewport-drawn-height viewport)))
               (width (/ (agent-ui-viewport-width viewport) scale))
               (height (/ (agent-ui-viewport-height viewport) scale)))
    (list (- x (/ width 2)) (- y (/ height 2)) width height)))

(defun agent-ui-viewport--set (viewport view)
  "VIEWPORT at VIEW from now on, drawn again too; not shown yet.
Its middle stays on the drawing: some of it is always seen."
  (setf (agent-ui-viewport-view viewport)
        (pcase view
          (`(,scale ,x . ,y)
           (cons scale (cons (max 0 (min x (agent-ui-viewport-drawn-width viewport)))
                             (max 0 (min y (agent-ui-viewport-drawn-height viewport))))))))
  (unless agent-ui-viewport--views
    (setq agent-ui-viewport--views (make-hash-table :test #'equal)))
  (puthash (agent-ui-viewport-id viewport) (agent-ui-viewport-view viewport) agent-ui-viewport--views))

(defun agent-ui-viewport--zoom-to (viewport scale &optional at)
  "VIEWPORT zoomed to SCALE, what's AT kept there: (X . Y) in its pixels.
AT nil: its middle.  At the least, all of it, it's fitted."
  (pcase-let* ((`(,x ,y ,width ,height) (agent-ui-viewport--box viewport))
               (old (agent-ui-viewport--scale viewport))
               (fit (agent-ui-viewport--fit-scale viewport))
               (new (min agent-ui-viewport--max-scale scale))
               (`(,left . ,top) (or at (cons (* old (/ width 2)) (* old (/ height 2))))))
    (agent-ui-viewport--set
     viewport
     ;; Within a hundredth: zoomed in, then out as much.
     (when (> new (* 1.01 fit))
       (cons new (cons (+ x (/ left old) (/ (- (/ (agent-ui-viewport-width viewport) 2.0) left) new))
                       (+ y (/ top old) (/ (- (/ (agent-ui-viewport-height viewport) 2.0) top) new))))))))

(defun agent-ui-viewport--move (viewport right down)
  "VIEWPORT moved RIGHT and DOWN over its drawing, in its own pixels."
  (pcase-let ((`(,x ,y ,width ,height) (agent-ui-viewport--box viewport))
              (scale (agent-ui-viewport--scale viewport)))
    (agent-ui-viewport--set viewport (cons scale (cons (+ x (/ width 2) (/ right scale))
                                                       (+ y (/ height 2) (/ down scale)))))))

(defun agent-ui-viewport--hidden (viewport way)
  "How much of VIEWPORT's drawing is hidden WAY of it, in its own pixels.
WAY: left, right, up or down.  0 or less, none."
  (pcase-let ((`(,x ,y ,width ,height) (agent-ui-viewport--box viewport)))
    (* (agent-ui-viewport--scale viewport)
       (pcase way
         ('left x)
         ('up y)
         ('right (- (agent-ui-viewport-drawn-width viewport) x width))
         ('down (- (agent-ui-viewport-drawn-height viewport) y height))))))

;; ====== DRAWN ======

(defun agent-ui-viewport--corner (viewport)
  "VIEWPORT's buttons, in its top right corner: ((LABEL HELP ACTION X Y W H)...).
Those of the zoom, how much it's zoomed (ACTION nil), then its own."
  (let* ((ctx (agent-ui-viewport-ctx viewport))
         (cw (plist-get ctx :char-width))
         (height (agent-ui-viewport--bar-height viewport))
         (x (- (agent-ui-viewport-width viewport) 8))
         (buttons nil))
    (pcase-dolist (`(,label . ,rest)
                   (reverse (append `(("−" "Zoom out (-)" agent-ui-viewport-zoom-out)
                                      (,(format "%3d%%" (round (* 100 (agent-ui-viewport--scale viewport)))) nil nil)
                                      ("+" "Zoom in (+)" agent-ui-viewport-zoom-in)
                                      ("Fit" "All of it (0)" agent-ui-viewport-fit))
                                    (agent-ui-viewport-buttons viewport))))
      (let ((width (* cw (+ 2 (string-width label)))))
        (setq x (- x width))
        (push `(,label ,@rest ,x 8 ,width ,height) buttons)
        (setq x (- x 4))))
    buttons))

(defun agent-ui-viewport--corner-svg (viewport)
  "VIEWPORT's border and the buttons in its corner, printed SVG."
  (let* ((ctx (agent-ui-viewport-ctx viewport))
         (width (agent-ui-viewport-width viewport)) (height (agent-ui-viewport-height viewport))
         (svg (svg-create width height))
         (behind (agent-ui-background)) (color (agent-ui-color 'default)))
    (svg-rectangle svg 0.5 0.5 (1- width) (1- height) :rx 6 :fill "none" :stroke (agent-ui-blend behind color 0.2))
    (pcase-dolist (`(,label ,_ ,action ,x ,y ,w ,h) (agent-ui-viewport--corner viewport))
      (svg-rectangle svg x y w h :rx 4 :fill (agent-ui-blend behind color (if action 0.12 0))
                     :stroke (if action (agent-ui-blend behind color 0.35) "none"))
      (agent-ui-chart--svg-text svg ctx label (+ x (/ w 2.0)) (+ y (* 0.68 h)) :text-anchor "middle"
                                :fill (if action color (agent-ui-color 'agent-ui-muted))))
    (agent-ui-svg-string svg)))

(defun agent-ui-viewport--image (viewport)
  "The image of VIEWPORT as it is now."
  (pcase-let ((`(,x ,y ,w ,h) (agent-ui-viewport--box viewport))
              (width (agent-ui-viewport-width viewport)) (height (agent-ui-viewport-height viewport)))
    (agent-ui-image
     (create-image
      (concat (format "<svg width=\"%d\" height=\"%d\" version=\"1.1\" xmlns=\"http://www.w3.org/2000/svg\">" width height)
              (format "<svg width=\"%d\" height=\"%d\" viewBox=\"%.2f %.2f %.2f %.2f\">" width height x y w h)
              (agent-ui-viewport-drawing viewport) "</svg>"
              (agent-ui-viewport--corner-svg viewport) "</svg>")
      'svg t :scale 1 :ascent 'center :pointer 'hand))))

(cl-defun agent-ui-viewport-text (id svg ctx &key width height drawn-width drawn-height spots buttons)
  "SVG, a drawing (svg.el's), as text showing it in a viewport, for CTX.
ID tells it from the others of the current buffer: one drawn there again
is where it was, a new one fitted.  WIDTH and HEIGHT: the viewport's, in
pixels; DRAWN-WIDTH and DRAWN-HEIGHT, the drawing's.  SPOTS: what a click
in the drawing does, ((X Y WIDTH HEIGHT ACTION HELP)...) in its pixels,
HELP what hovering it says (nil: that it folds or unfolds).
BUTTONS: those put in its corner, ((LABEL HELP ACTION)...), after the
zoom's.  An ACTION is a function of no argument."
  (let ((viewport (agent-ui-viewport--make
                   :id id :drawing (agent-ui-svg-string svg) :drawn-width drawn-width :drawn-height drawn-height
                   :width width :height height :spots spots :buttons buttons :ctx ctx
                   :view (and agent-ui-viewport--views (gethash id agent-ui-viewport--views)))))
    (add-hook 'agent-ui-removed-functions #'agent-ui-viewport--removed-h nil t)
    (propertize "chart" 'display (agent-ui-viewport--image viewport) 'agent-ui-viewport viewport
                'keymap agent-ui-viewport-map 'help-echo #'agent-ui-viewport--help)))

(defun agent-ui-viewport--removed-h (id &rest _)
  "The component ID gone from this canvas: another of its name starts fitted.
In `agent-ui-removed-functions'."
  (when agent-ui-viewport--views
    (remhash id agent-ui-viewport--views)))

(defun agent-ui-viewport--find (id)
  "The viewport ID of the current buffer, as last drawn: (VIEWPORT START . END)."
  (save-restriction
    (widen)
    (let ((pos (point-min)) (found nil))
      (while (and pos (not found))
        (let ((viewport (get-text-property pos 'agent-ui-viewport))
              (next (next-single-property-change pos 'agent-ui-viewport)))
          (when (and viewport (equal (agent-ui-viewport-id viewport) id))
            (setq found (cons viewport (cons pos (or next (point-max))))))
          (setq pos next)))
      found)))

(defun agent-ui-viewport--flush ()
  "The images viewports no longer show flushed from Emacs's cache."
  (when (fboundp 'image-flush)
    (dolist (image agent-ui-viewport--replaced)
      (image-flush image t)))
  (setq agent-ui-viewport--replaced nil))

(defun agent-ui-viewport--show (id)
  "The viewport ID of the current buffer shown where it is now."
  (pcase (agent-ui-viewport--find id)
    (`(,viewport ,start . ,end)
     (let ((image (agent-ui-viewport--image viewport))
           (old (get-text-property start 'display)))
       (unless (equal image old)
         (with-silent-modifications
           (put-text-property start end 'display image))
         (setq agent-ui-viewport--replaced (cons old (delete image agent-ui-viewport--replaced)))
         (when (> (length agent-ui-viewport--replaced) agent-ui-viewport--kept-images)
           (agent-ui-viewport--flush)))))))

(defun agent-ui-viewport--show-soon (id)
  "The viewport ID of the current buffer shown where it is now.
With more input there already (a wheel's events), in a moment, once for
them all: a timer already set isn't put off, however many come."
  (cond ((not (input-pending-p)) (agent-ui-viewport--show id))
        ((not (timerp agent-ui-viewport--timer))
         (setq agent-ui-viewport--timer
               (run-with-timer 0.03 nil (lambda (buffer)
                                          (when (buffer-live-p buffer)
                                            (with-current-buffer buffer
                                              (setq agent-ui-viewport--timer nil)
                                              (agent-ui-viewport--show id))))
                               (current-buffer))))))

;; ====== THE KEYBOARD ======

(defun agent-ui-viewport--here ()
  "The viewport at point; an error if there's none."
  (or (get-text-property (point) 'agent-ui-viewport)
      (user-error "No drawing to move or zoom here")))

(defun agent-ui-viewport-zoom-in ()
  "Zoom the drawing at point in, its middle kept."
  (interactive)
  (let ((viewport (agent-ui-viewport--here)))
    (agent-ui-viewport--zoom-to viewport (* (agent-ui-viewport--scale viewport) agent-ui-viewport--zoom-step))
    (agent-ui-viewport--show-soon (agent-ui-viewport-id viewport))))

(defun agent-ui-viewport-zoom-out ()
  "Zoom the drawing at point out, its middle kept, until all of it is seen."
  (interactive)
  (let ((viewport (agent-ui-viewport--here)))
    (agent-ui-viewport--zoom-to viewport (/ (agent-ui-viewport--scale viewport) agent-ui-viewport--zoom-step))
    (agent-ui-viewport--show-soon (agent-ui-viewport-id viewport))))

(defun agent-ui-viewport-fit ()
  "Show all of the drawing at point."
  (interactive)
  (let ((viewport (agent-ui-viewport--here)))
    (agent-ui-viewport--set viewport nil)
    (agent-ui-viewport--show-soon (agent-ui-viewport-id viewport))))

(defun agent-ui-viewport--go (way)
  "The drawing at point moved to show more of it WAY (left, right, up, down).
As far as it goes, no farther."
  (let* ((viewport (agent-ui-viewport--here))
         (step (min (max 0 (agent-ui-viewport--hidden viewport way))
                    (* agent-ui-viewport--move-step (if (memq way '(left right)) (agent-ui-viewport-width viewport)
                                                      (agent-ui-viewport-height viewport))))))
    (agent-ui-viewport--move viewport
                             (pcase way ('left (- step)) ('right step) (_ 0))
                             (pcase way ('up (- step)) ('down step) (_ 0)))
    (agent-ui-viewport--show-soon (agent-ui-viewport-id viewport))))

(defun agent-ui-viewport-left ()
  "Show more of the drawing at point on its left."
  (interactive)
  (agent-ui-viewport--go 'left))

(defun agent-ui-viewport-down ()
  "Show more of the drawing at point under it."
  (interactive)
  (agent-ui-viewport--go 'down))

(defun agent-ui-viewport-up ()
  "Show more of the drawing at point above it."
  (interactive)
  (agent-ui-viewport--go 'up))

(defun agent-ui-viewport-right ()
  "Show more of the drawing at point on its right."
  (interactive)
  (agent-ui-viewport--go 'right))

;; ====== THE MOUSE ======

(defun agent-ui-viewport--at (posn)
  "The viewport at POSN, a mouse event's place: (VIEWPORT X . Y), or nil.
X and Y: where in it, in its pixels."
  (when-let* ((window (posn-window posn))
              ((windowp window))
              (pos (posn-point posn))
              (viewport (get-text-property pos 'agent-ui-viewport (window-buffer window))))
    (cons viewport (posn-object-x-y posn))))

(defun agent-ui-viewport--action (viewport x y)
  "What a click at X, Y of VIEWPORT does: (ACTION . HELP), or nil.
Its corner's buttons first, over the drawing, then the drawing's spots."
  (if-let* ((button (seq-find (pcase-lambda (`(,_ ,_ ,_ ,left ,top ,width ,height))
                                (and (<= left x (+ left width)) (<= top y (+ top height))))
                              (agent-ui-viewport--corner viewport))))
      (cons (nth 2 button) (nth 1 button))
    (pcase-let* ((`(,left ,top . ,_) (agent-ui-viewport--box viewport))
                 (scale (agent-ui-viewport--scale viewport))
                 (x (+ left (/ x scale))) (y (+ top (/ y scale)))
                 (spot (seq-find (pcase-lambda (`(,left ,top ,width ,height . ,_))
                                   (and (<= left x (+ left width)) (<= top y (+ top height))))
                                 (agent-ui-viewport-spots viewport))))
      (and spot (cons (nth 4 spot) (or (nth 5 spot) "Click: fold or unfold it"))))))

(defun agent-ui-viewport--help (window _object _pos)
  "What hovering a viewport in WINDOW says: what a click there does.
Else how it's moved and zoomed.  While it's dragged, nothing: Emacs asks
for the hint before it reads the mouse's movement, and asking where the
mouse is (`mouse-pixel-position') would have it forget that movement."
  (unless agent-ui-viewport--dragging
    (agent-ui-viewport--hint window)))

(defun agent-ui-viewport--hint (window)
  "The hint for where the mouse is, over a viewport in WINDOW."
  (pcase-let* ((`(,_ ,x . ,y) (mouse-pixel-position))
               (posn (and x y (posn-at-x-y x y (window-frame window))))
               (`(,viewport ,x . ,y) (and posn (agent-ui-viewport--at posn))))
    (or (and viewport x y (cdr (agent-ui-viewport--action viewport x y)))
        (format "Drag to move it, pinch or %s+wheel to zoom; keys: + - 0, h j k l"
                (if (eq system-type 'darwin) "Cmd" "Ctrl")))))

(defun agent-ui-viewport--click (posn)
  "A click at POSN, in a viewport of the current buffer, point there."
  (pcase-let* ((`(,viewport ,x . ,y) (agent-ui-viewport--at posn)))
    (when-let* ((viewport viewport)
                (action (car (agent-ui-viewport--action viewport x y))))
      (agent-ui--press-spot (current-buffer) (posn-point posn) action))))

(defun agent-ui-viewport--pressed-at (posn)
  "Where on the screen POSN, a press in a window's text, was: (X . Y).
As `mouse-absolute-pixel-position' says it, but of the press: Emacs busy,
the mouse has moved on by the time its command runs."
  (pcase-let ((`(,left ,top . ,_) (window-absolute-body-pixel-edges (posn-window posn)))
              (`(,x . ,y) (posn-x-y posn)))
    (cons (+ left x) (+ top y))))

(defun agent-ui-viewport--drag-goes-on-p (event)
  "Non-nil if EVENT, read during a drag, doesn't end it.
The wheel and the trackpad's gestures don't: a finger brushing it with the
button held.  They do nothing meanwhile."
  (memq (event-basic-type event)
        '(mouse-movement switch-frame select-window help-echo pinch touch-end
          wheel-up wheel-down wheel-left wheel-right)))

(defun agent-ui-viewport-drag (event)
  "Move the drawing pressed (EVENT) with the mouse, until it's let go.
Not moved: a click, on what's there (a graph's group: it's folded; a node:
what the code drawing it says)."
  (interactive "e")
  (let* ((posn (event-start event))
         (id (when-let* ((at (agent-ui-viewport--at posn))) (agent-ui-viewport-id (car at))))
         (last (agent-ui-viewport--pressed-at posn))
         (moved nil) (event nil)
         (agent-ui-viewport--dragging t)
         (follow (lambda ()
                   (when-let* ((now (mouse-absolute-pixel-position))
                               (right (- (car now) (car last))) (down (- (cdr now) (cdr last)))
                               ((or moved (> (max (abs right) (abs down)) agent-ui-viewport--slack)))
                               ;; Found again: its component may have been drawn meanwhile.
                               (viewport (car (agent-ui-viewport--find id))))
                     (setq moved t last now)
                     (agent-ui-viewport--move viewport (- right) (- down))))))
    (select-window (posn-window posn))
    (deactivate-mark)
    (goto-char (posn-point posn))
    (track-mouse
      ;; The pointer as it is, over anything.
      (setq track-mouse 'dragging)
      (while (agent-ui-viewport--drag-goes-on-p (setq event (read-event)))
        (when (and (mouse-movement-p event) (funcall follow))
          (agent-ui-viewport--show-soon id))))
    (when (eq (event-basic-type event) 'mouse-1)
      ;; Emacs busy meanwhile reads the button let go, never the movements
      ;; before it: as far as the mouse went.
      (funcall follow))
    (cond ((not (eq (event-basic-type event) 'mouse-1))
           (push event unread-command-events))
          (moved (agent-ui-viewport--show id))
          (t (agent-ui-viewport--click posn)))))

(defun agent-ui-viewport--wheel-factor (event)
  "What wheel EVENT zooms by: 1.1 a notch, less for a trackpad's few pixels."
  (let ((pixels (cdr-safe (nth 4 event))))
    (expt 1.1 (* (if (memq (event-basic-type event) '(wheel-up mouse-4)) 1 -1)
                 (if (and (numberp pixels) (/= pixels 0)) (min 1.0 (/ (abs pixels) 20.0)) 1)))))

(defun agent-ui-viewport--zoom-at (event scale)
  "The viewport EVENT is on zoomed at the pointer, to what SCALE returns.
SCALE: a function of its scale now."
  (pcase (agent-ui-viewport--at (event-start event))
    (`(,viewport . ,at)
     (with-current-buffer (window-buffer (posn-window (event-start event)))
       (agent-ui-viewport--zoom-to viewport (funcall scale (agent-ui-viewport--scale viewport)) at)
       (agent-ui-viewport--show-soon (agent-ui-viewport-id viewport))))))

(defun agent-ui-viewport-wheel (event)
  "Zoom the drawing under the pointer, what's there kept there (EVENT)."
  (interactive "e")
  (agent-ui-viewport--zoom-at event (lambda (scale) (* scale (agent-ui-viewport--wheel-factor event)))))

(defun agent-ui-viewport-pinch (event)
  "Zoom the drawing under the fingers pinching it (EVENT)."
  (interactive "e")
  (agent-ui-viewport--zoom-at
   event
   (lambda (scale)
     ;; A pinch's first event moved nothing yet (as `text-scale-pinch' tells).
     (when (or (not agent-ui-viewport--pinched)
               (and (zerop (nth 2 event)) (zerop (nth 3 event)) (zerop (nth 5 event))))
       (setq agent-ui-viewport--pinched scale))
     (* agent-ui-viewport--pinched (nth 4 event)))))

(defun agent-ui-viewport--way-key (way command)
  "A key's binding: COMMAND, while more of the drawing at point is hidden WAY.
Else none: the key is what it is under the viewport's (j, evil's next
line), so that point isn't kept on it."
  `(menu-item "" ,command
              :filter ,(lambda (command)
                         (when-let* ((viewport (get-text-property (point) 'agent-ui-viewport))
                                     ((>= (agent-ui-viewport--hidden viewport way) 1)))
                           command))))

(defvar-keymap agent-ui-viewport-map
  :doc "Keys on a drawing in a viewport."
  "+" #'agent-ui-viewport-zoom-in
  "=" #'agent-ui-viewport-zoom-in
  "-" #'agent-ui-viewport-zoom-out
  "0" #'agent-ui-viewport-fit
  "h" (agent-ui-viewport--way-key 'left #'agent-ui-viewport-left)
  "j" (agent-ui-viewport--way-key 'down #'agent-ui-viewport-down)
  "k" (agent-ui-viewport--way-key 'up #'agent-ui-viewport-up)
  "l" (agent-ui-viewport--way-key 'right #'agent-ui-viewport-right)
  "<down-mouse-1>" #'agent-ui-viewport-drag
  "<double-down-mouse-1>" #'agent-ui-viewport-drag
  "<triple-down-mouse-1>" #'agent-ui-viewport-drag
  "C-<wheel-up>" #'agent-ui-viewport-wheel
  "C-<wheel-down>" #'agent-ui-viewport-wheel
  "s-<wheel-up>" #'agent-ui-viewport-wheel
  "s-<wheel-down>" #'agent-ui-viewport-wheel
  "C-<mouse-4>" #'agent-ui-viewport-wheel
  "C-<mouse-5>" #'agent-ui-viewport-wheel
  "<pinch>" #'agent-ui-viewport-pinch)

(provide 'agent-ui-viewport)

;;; agent-ui-viewport.el ends here
