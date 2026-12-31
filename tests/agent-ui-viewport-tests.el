;;; agent-ui-viewport-tests.el --- Tests for Agent UI: a drawing to move and zoom  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-viewport.el: a graph's viewport.  Fitted at first, whatever scale
;; that takes; zoomed at the pointer, moved by a drag and by keys, those with
;; nothing more to show left to what's under them; where it is kept as it's
;; drawn again; a click on a group folds it wherever it's seen; its buttons;
;; a graph without one, a terminal's, a panel's, as ever.

;;; Code:

(require 'agent-ui-components-test-helper)
(require 'agent-ui-viewport)

;; ====== HELPERS ======

(defun agent-ui-test-viewport--graph (&rest more)
  "A graph larger than a pane: 24 steps in a row, in two groups; MORE of it."
  (append more
          (list :type "graph" :id "g" :viewport 30
                :groups (cl-loop for group in '("one" "two")
                                 collect (list :id group :nodes (cl-loop for i below 12 collect (format "%s step %d" group i))))
                :edges (cl-loop for group in '("one" "two")
                                append (cl-loop for i below 11 collect
                                                (list (format "%s step %d" group i) (format "%s step %d" group (1+ i))))))))

(defun agent-ui-test-viewport--draw (component &rest ctx)
  "COMPONENT drawn for the GUI, 100 columns of 8 by 16 pixels, with CTX."
  (agent-ui-render component (append ctx (agent-ui-context :width 100 :graphic t :char-width 8 :line-height 16
                                                           :id (plist-get component :id)))))

(defmacro agent-ui-test-viewport (component &rest body)
  "BODY in a buffer shown, COMPONENT drawn in it, point on its viewport.
`viewport': a function returning it as it is now; `draw': one drawing a
component there in its place."
  (declare (indent 1))
  `(save-window-excursion
     (with-temp-buffer
       (set-window-buffer nil (current-buffer))
       (let* ((agent-ui-viewport--replaced nil)
              (draw (lambda (component &rest ctx)
                      (erase-buffer)
                      (insert (apply #'agent-ui-test-viewport--draw component ctx) "\nafter\n")
                      (goto-char (point-min))))
              (viewport (lambda () (get-text-property (point-min) 'agent-ui-viewport))))
         (ignore viewport)
         (funcall draw ,component)
         ,@body))))

(defun agent-ui-test-viewport--start ()
  "Where the buffer's viewport is."
  (or (text-property-not-all (point-min) (point-max) 'agent-ui-viewport nil) (point-min)))

(defun agent-ui-test-viewport--posn (x y)
  "A mouse event's place, X and Y in the buffer's viewport."
  (let ((pos (agent-ui-test-viewport--start)))
    (list (selected-window) pos (cons x y) 0 nil pos '(0 . 0) nil (cons x y) '(800 . 480))))

(defun agent-ui-test-viewport--under (viewport x y)
  "The point of VIEWPORT's drawing under X, Y of it, rounded."
  (pcase-let ((`(,left ,top . ,_) (agent-ui-viewport--box viewport))
              (scale (agent-ui-viewport--scale viewport)))
    (list (round (+ left (/ x scale))) (round (+ top (/ y scale))))))

(defun agent-ui-test-viewport--seen ()
  "The part of the drawing the image at the buffer's start shows: its viewBox."
  (let ((data (plist-get (cdr (get-text-property (point-min) 'display)) :data)))
    (string-match "viewBox=\"\\([^\"]+\\)\"" data)
    (mapcar #'string-to-number (split-string (match-string 1 data)))))

(defun agent-ui-test-viewport--drag (from &rest to)
  "The mouse pressed at FROM, moved to each of TO, let go: (X . Y) each.
One of TO that's a symbol: that event, there; a character: that key;
\(unread X . Y): there, its movement not read, the first one before the
press is."
  (let* ((at (if (eq (car-safe (car to)) 'unread) (cdar to) from)) (rest to))
    (cl-letf (((symbol-function 'mouse-absolute-pixel-position) (lambda () at))
              ((symbol-function 'window-absolute-body-pixel-edges) (lambda (&rest _) '(0 0 800 480)))
              ((symbol-function 'read-event)
               (lambda (&rest _)
                 (let ((next (if rest (pop rest) 'mouse-1)))
                   (when (eq (car-safe next) 'unread)
                     (setq at (cdr next) next (if rest (pop rest) 'mouse-1)))
                   (when (consp next)
                     (setq at next next 'mouse-movement))
                   (if (characterp next)
                       next
                     (list next (agent-ui-test-viewport--posn (car at) (cdr at))))))))
      (agent-ui-viewport-drag (list 'down-mouse-1 (agent-ui-test-viewport--posn (car from) (cdr from)))))))

;; ====== DRAWN ======

(ert-deftest agent-ui-viewport/fitted-at-first ()
  "A graph too large for its pane is text without a viewport; with one, a
picture of the viewport's size, all of the graph in it, in its middle."
  (let ((plain (agent-ui-test-viewport--graph)))
    (cl-remf plain :viewport)
    (should (string-search "▾ one" (agent-ui-test-viewport--draw plain))))
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (let* ((viewport (funcall viewport))
           (dom (with-temp-buffer
                  (insert (plist-get (cdr (get-text-property 0 'display (agent-ui-test-viewport--draw
                                                                         (agent-ui-test-viewport--graph))))
                                     :data))
                  (libxml-parse-xml-region (point-min) (point-max)))))
      (should (equal (list (dom-attr dom 'width) (dom-attr dom 'height)) '("800" "480")))
      (should (< (agent-ui-viewport--scale viewport) 0.6))
      (pcase-let ((`(,x ,y ,w ,h) (agent-ui-test-viewport--seen)))
        (should (and (<= x 0) (<= y 0)))
        (should (>= (+ x w) (agent-ui-viewport-drawn-width viewport)))
        (should (>= (+ y h) (agent-ui-viewport-drawn-height viewport))))
      ;; Its groups' buttons under it, as under any graph's.
      (should (string-search "▾ one   ▾ two" (buffer-string)))))
  ;; A small graph isn't drawn larger than it is.
  (agent-ui-test-viewport '(:type "graph" :id "g" :viewport 20 :nodes ("a"))
    (should (= (agent-ui-viewport--scale (funcall viewport)) 1.0))))

(ert-deftest agent-ui-viewport/elsewhere-as-ever ()
  "In a terminal, text, the same as without.  In a panel, a snapshot, drawn
still: a picture, nothing to move.  Wrong heights are refused."
  (let ((plain (agent-ui-test-viewport--graph)))
    (cl-remf plain :viewport)
    (should (equal (agent-ui-test-aue-draw (agent-ui-test-viewport--graph)) (agent-ui-test-aue-draw plain))))
  (let ((still (agent-ui-test-viewport--draw (agent-ui-test-viewport--graph) :still t)))
    (should (equal (substring-no-properties still) "chart"))
    (should-not (get-text-property 0 'agent-ui-viewport still)))
  (let ((panel (agent-ui-test-viewport--draw (list :type "panel" :id "p" :children (list (agent-ui-test-viewport--graph))))))
    (should-not (text-property-not-all 0 (length panel) 'agent-ui-viewport nil panel))
    (should (text-property-not-all 0 (length panel) 'display nil panel)))
  (dolist (lines '(4 0 501))
    (should (string-match-p "viewport is its height in lines, 5 to 500"
                            (agent-ui-test-aue-error `(:type "graph" :nodes ("a") :viewport ,lines))))))

(ert-deftest agent-ui-viewport/kept-as-drawn-again ()
  "Drawn again, changed, it's where it was, at the same zoom; at another size,
around the same middle; removed, one of the same name starts fitted."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (agent-ui-viewport--zoom-to (funcall viewport) 1.5 '(200 . 100))
    (agent-ui-viewport--move (funcall viewport) 30 -20)
    (let ((box (agent-ui-viewport--box (funcall viewport)))
          (middle (agent-ui-test-viewport--under (funcall viewport) 400 240)))
      (funcall draw (agent-ui-test-viewport--graph :nodes '("another")))
      (should (equal (agent-ui-viewport--box (funcall viewport)) box))
      (funcall draw (plist-put (agent-ui-test-viewport--graph) :viewport 12))
      (should (= (agent-ui-viewport--scale (funcall viewport)) 1.5))
      (should (equal (agent-ui-test-viewport--under (funcall viewport) 400 96) middle)))
    (run-hook-with-args 'agent-ui-removed-functions "g")
    (funcall draw (agent-ui-test-viewport--graph))
    (should-not (agent-ui-viewport-view (funcall viewport)))))

;; ====== MOVED AND ZOOMED ======

(ert-deftest agent-ui-viewport/zooms-at-the-pointer ()
  "Ctrl+wheel and a pinch keep what's under the pointer there; the image
shows it.  Zoomed out as far as it goes, it's fitted."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (cl-flet ((under () (agent-ui-test-viewport--under (funcall viewport) 600 200))
              (scale () (agent-ui-viewport--scale (funcall viewport))))
      (let ((under (under)) (scale (scale)) (posn (agent-ui-test-viewport--posn 600 200)))
        (dotimes (_ 5)
          (agent-ui-viewport-wheel (list 'C-wheel-up posn)))
        (should (< (abs (- (scale) (* scale (expt 1.1 5)))) 0.001))
        (should (equal (under) under))
        (should (< (abs (- (nth 2 (agent-ui-test-viewport--seen)) (/ 800 (scale)))) 0.1))
        ;; A trackpad's few pixels: less.
        (setq scale (scale))
        (agent-ui-viewport-wheel (list 'C-wheel-up posn 1 1 '(0 . 2.0)))
        (should (< scale (scale) (* 1.02 scale)))
        ;; A pinch's scale is from where it began.
        (setq scale (scale))
        (pcase-dolist (`(,pinched ,dx) '((1.0 0) (1.2 1) (1.5 1)))
          (agent-ui-viewport-pinch (list 'pinch posn dx 0 pinched 0)))
        (should (< (abs (- (scale) (* 1.5 scale))) 0.001))
        (should (equal (under) under))
        (dotimes (_ 60)
          (agent-ui-viewport-wheel (list 'C-wheel-down posn)))
        (should-not (agent-ui-viewport-view (funcall viewport)))
        (dotimes (_ 90)
          (agent-ui-viewport-wheel (list 'C-wheel-up posn)))
        (should (= (scale) agent-ui-viewport--max-scale))))))

(ert-deftest agent-ui-viewport/a-drag-moves-it ()
  "The drawing follows the mouse, pressed, and stays partly in view however
far; its text isn't touched.  Fewer than 4 pixels are no drag.  Images no
longer shown are flushed, several at a time."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (agent-ui-viewport--zoom-to (funcall viewport) 2.0)
    (let ((under (agent-ui-test-viewport--under (funcall viewport) 300 200))
          (text (buffer-string)))
      (agent-ui-test-viewport--drag '(300 . 200) '(310 . 210) '(400 . 250))
      (should (equal (agent-ui-test-viewport--under (funcall viewport) 400 250) under))
      (should (< (abs (- (car (agent-ui-test-viewport--seen)) (car (agent-ui-viewport--box (funcall viewport))))) 0.1))
      (should (equal (substring-no-properties text) (buffer-substring-no-properties (point-min) (point-max)))))
    (let ((box (agent-ui-viewport--box (funcall viewport))))
      (agent-ui-test-viewport--drag '(300 . 200) '(302 . 201))
      (should (equal (agent-ui-viewport--box (funcall viewport)) box)))
    (agent-ui-test-viewport--drag '(0 . 0) '(90000 . 90000))
    (should (equal (agent-ui-test-viewport--under (funcall viewport) 400 240) '(0 0)))
    (let ((flushed 0))
      (cl-letf (((symbol-function 'image-flush) (lambda (&rest _) (cl-incf flushed))))
        (apply #'agent-ui-test-viewport--drag '(0 . 0) (cl-loop for i from 1 to 40 collect (cons (* -5 i) 0))))
      (should (>= flushed 26))
      (should (<= (length agent-ui-viewport--replaced) agent-ui-viewport--kept-images)))))

(ert-deftest agent-ui-viewport/fast-steps-gathered ()
  "With more input waiting, a step isn't shown at once: the last is, a moment
later."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (let ((seen (agent-ui-test-viewport--seen)))
      (cl-letf (((symbol-function 'input-pending-p) #'always))
        (agent-ui-viewport-zoom-in)
        ;; Not put off by those after it.
        (let ((timer agent-ui-viewport--timer))
          (dotimes (_ 2)
            (agent-ui-viewport-zoom-in))
          (should (eq agent-ui-viewport--timer timer))))
      (should (equal (agent-ui-test-viewport--seen) seen))
      (should (timerp agent-ui-viewport--timer))
      (while (timerp agent-ui-viewport--timer)
        (sleep-for 0.01))
      (should (< (nth 2 (agent-ui-test-viewport--seen)) (nth 2 seen))))))

(ert-deftest agent-ui-viewport/keys ()
  "On it, + and - zoom, 0 fits, h j k l move as far as there's more to see;
where there's none, the key is what's under: point isn't kept on it."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (use-local-map (define-keymap "j" #'next-line "k" #'previous-line "h" #'backward-char "l" #'forward-char))
    (cl-flet ((press (key) (call-interactively (key-binding (kbd key)))))
      (should (equal (mapcar (lambda (key) (key-binding (kbd key))) '("h" "j" "k" "l"))
                     '(backward-char next-line previous-line forward-char)))
      (let ((fit (agent-ui-viewport--scale (funcall viewport))))
        (press "+")
        (press "+")
        (press "-")
        (should (< (abs (- (agent-ui-viewport--scale (funcall viewport)) (* 1.25 fit))) 0.001))
        (dotimes (_ 10) (press "+")))
      (dolist (way '(("l" 0 1 forward-char) ("h" 0 -1 backward-char) ("j" 1 1 next-line) ("k" 1 -1 previous-line)))
        (pcase-let ((`(,key ,axis ,sign ,under) way) (steps 0))
          (while (and (not (eq (key-binding (kbd key)) under)) (< steps 100))
            (let ((before (nth axis (agent-ui-viewport--box (funcall viewport)))))
              (press key)
              (should (> (* sign (- (nth axis (agent-ui-viewport--box (funcall viewport))) before)) 0)))
            (cl-incf steps))
          (should (< 0 steps 100))
          ;; At its edge, not past it.
          (should (< (abs (agent-ui-viewport--hidden (funcall viewport) (pcase key ("l" 'right) ("h" 'left) ("j" 'down) (_ 'up))))
                     1))))
      (press "0")
      (should-not (agent-ui-viewport-view (funcall viewport)))
      ;; Elsewhere, no key of its.
      (forward-line 1)
      (should-not (eq (key-binding "+") 'agent-ui-viewport-zoom-in))
      (should-error (agent-ui-viewport-fit) :type 'user-error))))

(ert-deftest agent-ui-viewport/a-drag-s-hint-keeps-its-movements ()
  "As Emacs does it: a movement's hint is asked for before the movement is
read, and one asking where the mouse is has Emacs forget it (the C code's
flag, cleared).  Dragged, the hint doesn't ask; before and after, it does."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (agent-ui-viewport--zoom-to (funcall viewport) 2.0)
    (let* ((at '(300 . 200)) (asked 0)
           (hint (lambda () (funcall (get-text-property (point-min) 'help-echo) (selected-window) nil (point-min))))
           (under (agent-ui-test-viewport--under (funcall viewport) 300 200))
           (steps '((320 . 210) (360 . 230) (400 . 250))))
      (cl-letf (((symbol-function 'mouse-pixel-position)
                 (lambda () (cl-incf asked) (list (selected-frame))))
                ((symbol-function 'mouse-absolute-pixel-position) (lambda () at))
                ((symbol-function 'window-absolute-body-pixel-edges) (lambda (&rest _) '(0 0 800 480)))
                ((symbol-function 'read-event)
                 (lambda (&rest _)
                   (let ((event nil))
                     (while (and steps (not event))
                       (setq at (pop steps))
                       (let ((before asked))
                         (funcall hint)
                         (when (= asked before)
                           (setq event 'mouse-movement))))
                     (list (or event 'drag-mouse-1) (agent-ui-test-viewport--posn (car at) (cdr at)))))))
        (should (stringp (funcall hint)))
        (agent-ui-viewport-drag (list 'down-mouse-1 (agent-ui-test-viewport--posn 300 200)))
        (should (equal (agent-ui-test-viewport--under (funcall viewport) 400 250) under))
        (should (= asked 1))
        (should (stringp (funcall hint)))))))

(ert-deftest agent-ui-viewport/a-drag-ends-where-let-go ()
  "Emacs busy as the mouse moved, its movements not read, the first ones or
the last: the drawing is where the mouse let it go."
  (dolist (steps '(((unread 400 . 250)) ((330 . 210) (unread 400 . 250))))
    (agent-ui-test-viewport (agent-ui-test-viewport--graph)
      (agent-ui-viewport--zoom-to (funcall viewport) 2.0)
      (let ((under (agent-ui-test-viewport--under (funcall viewport) 300 200)))
        (apply #'agent-ui-test-viewport--drag '(300 . 200) steps)
        (should (equal (agent-ui-test-viewport--under (funcall viewport) 400 250) under))
        (should (< (abs (- (car (agent-ui-test-viewport--seen)) (car (agent-ui-viewport--box (funcall viewport))))) 0.1))))))

(ert-deftest agent-ui-viewport/a-drag-goes-on-until-let-go ()
  "The wheel or a gesture, the button held, doesn't end the drag, fitted or
zoomed; a key does, and is read again as a key."
  (dolist (scale '(nil 2.0))
    (agent-ui-test-viewport (agent-ui-test-viewport--graph)
      (when scale
        (agent-ui-viewport--zoom-to (funcall viewport) scale))
      (let ((under (agent-ui-test-viewport--under (funcall viewport) 300 200)))
        (agent-ui-test-viewport--drag '(300 . 200) '(310 . 200) 'wheel-up 's-wheel-down 'pinch 'touch-end '(340 . 210))
        (should (equal (agent-ui-test-viewport--under (funcall viewport) 340 210) under)))))
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (let ((unread-command-events nil))
      (agent-ui-test-viewport--drag '(300 . 200) ?q)
      (should (equal unread-command-events '(?q))))))

(ert-deftest agent-ui-viewport/the-wheel-s-keys ()
  "Ctrl+wheel and Cmd+wheel zoom; a plain wheel is left to the window.  The
hint names the one that works on this system."
  (dolist (key '("C-<wheel-up>" "C-<wheel-down>" "s-<wheel-up>" "s-<wheel-down>"))
    (should (eq (keymap-lookup agent-ui-viewport-map key) 'agent-ui-viewport-wheel)))
  (should-not (keymap-lookup agent-ui-viewport-map "<wheel-up>"))
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (cl-letf (((symbol-function 'mouse-pixel-position) (lambda () (list (selected-frame)))))
      (pcase-dolist (`(,system-type . ,key) '((darwin . "Cmd\\+wheel") (gnu/linux . "Ctrl\\+wheel")))
        (should (string-match-p key (agent-ui-viewport--help (selected-window) nil (point-min))))))
    (let ((scale (agent-ui-viewport--scale (funcall viewport))))
      (agent-ui-viewport-wheel (list 's-wheel-up (agent-ui-test-viewport--posn 600 200)))
      (should (< (abs (- (agent-ui-viewport--scale (funcall viewport)) (* 1.1 scale))) 0.001)))))

;; ====== CLICKED ======

(ert-deftest agent-ui-viewport/a-click-folds ()
  "On a group's title or its folded box, zoomed and moved, a click folds or
unfolds it; elsewhere, nothing.  Its corner's buttons are over the drawing."
  (agent-ui-test-aue-canvas
    (cl-letf (((symbol-function 'agent-ui--context)
               (lambda () (agent-ui-context :width 100 :graphic t :char-width 8 :line-height 16))))
      (save-window-excursion
        (set-window-buffer nil canvas)
        (with-current-buffer canvas
          (agent-ui-show (agent-ui-test-viewport--graph) :canvas canvas)
          (agent-ui--flush)
          (cl-flet* ((viewport () (get-text-property (agent-ui-test-viewport--start) 'agent-ui-viewport))
                     (click (x y)
                       (agent-ui-test-viewport--drag (cons x y))
                       (agent-ui--flush))
                     (click-first ()
                       ;; The first spot, 300 pixels across and 200 down.
                       (pcase-let ((`(,x ,y . ,_) (car (last (agent-ui-viewport-spots (viewport)))))
                                   (vp (viewport)))
                         (agent-ui-viewport--set vp (cons 1.5 (cons (+ x (/ (- (/ (agent-ui-viewport-width vp) 2.0) 300) 1.5))
                                                                    (+ y (/ (- (/ (agent-ui-viewport-height vp) 2.0) 200) 1.5)))))
                         (click 305 205))))
            (goto-char (point-min))
            (click-first)
            (should (= (length (plist-get (agent-ui-get "g" :canvas canvas) :folded)) 1))
            (should (= (agent-ui-viewport--scale (viewport)) 1.5))
            (click 5 400)
            (should (= (length (plist-get (agent-ui-get "g" :canvas canvas) :folded)) 1))
            ;; Its Fit, over whatever is there.
            (pcase-let ((`(,_ ,_ ,_ ,x ,y ,w ,h) (assoc "Fit" (agent-ui-viewport--corner (viewport)))))
              (click (+ x (/ w 2)) (+ y (/ h 2))))
            (should-not (agent-ui-viewport-view (viewport)))))))))

(ert-deftest agent-ui-viewport/of-other-code ()
  "Drawn still by code of its own, it moves and zooms, its clicks and more
buttons that code's; no buttons under it."
  (let* ((did nil)
         (own (list :id "mine" :fold (lambda (id) (when (equal id "one") (lambda () (push id did))))
                    :buttons (list (list "Shrink" "Smaller" (lambda () (push 'shrink did)))))))
    (agent-ui-test-viewport (agent-ui-test-viewport--graph)
      (funcall draw (agent-ui-test-viewport--graph) :still t :viewport own)
      (let ((viewport (funcall viewport)))
        (should (equal (agent-ui-viewport-id viewport) "mine"))
        (should (string-prefix-p "chart\nafter" (buffer-string)))
        (should (= (length (agent-ui-viewport-spots viewport)) 1))
        (pcase-let ((`(,x ,y . ,_) (car (agent-ui-viewport-spots viewport)))
                    (`(,left ,top . ,_) (agent-ui-viewport--box viewport))
                    (scale (agent-ui-viewport--scale viewport))
                    (`(,_ ,help ,_ ,bx ,by . ,_) (assoc "Shrink" (agent-ui-viewport--corner viewport))))
          (should (equal help "Smaller"))
          (agent-ui-test-viewport--drag (cons (+ 2 (* scale (- x left))) (+ 2 (* scale (- y top)))))
          (agent-ui-test-viewport--drag (cons (+ bx 3) (+ by 3)))))
      (should (equal did '(shrink "one"))))))

;; A node's action, given by the code drawing it.

(defun agent-ui-test-viewport--at-node (viewport id)
  "Where the middle of node ID is in VIEWPORT, in its pixels: (X . Y).
Read from its label in the drawing."
  (let ((drawing (agent-ui-viewport-drawing viewport)))
    (should (string-match (format "<text\\([^>]*\\)>[ \n]*%s[ \n]*<" (regexp-quote id)) drawing))
    (let ((attributes (match-string 1 drawing)))
      (cl-flet ((attribute (name)
                  (should (string-match (format "\\_<%s=\"\\([0-9.]+\\)\"" name) attributes))
                  (string-to-number (match-string 1 attributes))))
        (pcase-let ((`(,left ,top . ,_) (agent-ui-viewport--box viewport))
                    (scale (agent-ui-viewport--scale viewport)))
          (cons (round (* scale (- (attribute "x") left)))
                (round (* scale (- (attribute "y") 3 top)))))))))

(ert-deftest agent-ui-viewport/a-click-on-a-node ()
  "A node with an action of the code drawing it: a click calls it, once, and
hovering says its help, fitted, zoomed in, moved and drawn again.  A drag
from it moves the drawing, nothing called.  A node with none and an empty
place do nothing."
  (let* ((did nil)
         (own (list :id "mine"
                    :click (lambda (id) (unless (equal id "one step 4") (lambda () (push id did))))
                    :help (lambda (id) (concat "Title of " id)))))
    (agent-ui-test-viewport (agent-ui-test-viewport--graph)
      (cl-flet* ((at (id) (agent-ui-test-viewport--at-node (funcall viewport) id))
                 (clicked (id)
                   (setq did nil)
                   (agent-ui-test-viewport--drag (at id))
                   (prog1 did (setq did nil)))
                 (says (id)
                   (pcase-let ((`(,x . ,y) (at id)))
                     (cdr (agent-ui-viewport--action (funcall viewport) x y)))))
        (funcall draw (agent-ui-test-viewport--graph) :still t :viewport own)
        (should (equal (clicked "one step 3") '("one step 3")))
        (should (equal (clicked "two step 11") '("two step 11")))
        (should (equal (says "one step 3") "Title of one step 3"))
        (should (eq (plist-get (cdr (get-text-property (point-min) 'display)) :pointer) 'hand))
        (should-not (clicked "one step 4"))
        (should-not (says "one step 4"))
        (agent-ui-test-viewport--drag '(5 . 400))
        (should-not did)
        ;; Zoomed in, moved, drawn again.
        (agent-ui-viewport--zoom-to (funcall viewport) 1.5 (at "one step 3"))
        (should (equal (clicked "one step 3") '("one step 3")))
        (agent-ui-viewport--move (funcall viewport) 40 -30)
        (should (equal (clicked "one step 3") '("one step 3")))
        (funcall draw (agent-ui-test-viewport--graph :nodes '("another")) :still t :viewport own)
        (should (equal (clicked "one step 3") '("one step 3")))
        ;; Dragged from it.
        (pcase-let* ((`(,x . ,y) (at "one step 3"))
                     (under (agent-ui-test-viewport--under (funcall viewport) x y)))
          (agent-ui-test-viewport--drag (cons x y) (cons (+ x 20) (+ y 5)) (cons (+ x 60) (+ y 20)))
          (should-not did)
          (should (equal (agent-ui-test-viewport--under (funcall viewport) (+ x 60) (+ y 20)) under)))
        (should (equal (clicked "one step 3") '("one step 3")))))))

(ert-deftest agent-ui-viewport/a-node-no-button ()
  "Without an action for nodes, only the groups are to click, as they say; a
graph without groups has its nodes' too; with no help, one of its own."
  (agent-ui-test-viewport (agent-ui-test-viewport--graph)
    (let ((spots (agent-ui-viewport-spots (funcall viewport))))
      (should (= (length spots) 2))
      (should-not (seq-some (lambda (spot) (nth 5 spot)) spots)))
    (let ((plain '(:type "graph" :id "g" :viewport 20 :nodes ("a" "b"))))
      (funcall draw plain)
      (should-not (agent-ui-viewport-spots (funcall viewport)))
      (funcall draw plain :still t :viewport (list :id "g" :click (lambda (id) (and (equal id "a") #'ignore))))
      (should (equal (mapcar (lambda (spot) (nthcdr 4 spot)) (agent-ui-viewport-spots (funcall viewport)))
                     '((ignore "Click it")))))))

(provide 'agent-ui-viewport-tests)

;;; agent-ui-viewport-tests.el ends here
