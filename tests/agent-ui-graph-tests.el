;;; agent-ui-graph-tests.el --- Tests for Agent UI: the graph component  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-graph.el: the graph component, drawn as text at a width and in the
;; GUI, checked (what's wrong said), changed; its example right.

;;; Code:

(require 'agent-ui-components-test-helper)

(defun agent-ui-test-aue-crossings (svg)
  "The edges of graph SVG (paths with an arrow) crossing a box (a rect): a
list of (D . BOX), D the path's, BOX (X Y W H). Their points sampled along
each line and curve; a box's own edge (2 px) not counted."
  (let ((boxes nil) (crossings nil) (start 0))
    (while (string-match "<rect width=\"\\([0-9.]+\\)\" height=\"\\([0-9.]+\\)\" x=\"\\([0-9.-]+\\)\" y=\"\\([0-9.-]+\\)\"" svg start)
      (push (mapcar #'string-to-number (list (match-string 3 svg) (match-string 4 svg) (match-string 1 svg) (match-string 2 svg)))
            boxes)
      (setq start (match-end 0)))
    (setq start 0)
    (while (string-match "<path d=\"\\([^\"]+\\)\"[^>]*marker-end" svg start)
      ;; Where it ended, first: reading the path changes the match data.
      (let ((d (match-string 1 svg)))
        (setq start (match-end 0))
        (dolist (box boxes)
          (when (seq-some (lambda (p) (agent-ui-test-graph-in-p p box)) (agent-ui-test-graph-points d))
            (push (cons d box) crossings)))))
    crossings))

(ert-deftest agent-ui-components/graph-a-long-chain ()
  "A chain of 500 nodes (as many as it takes): laid out, a layer each,
drawn as text, past no nesting limit (doom-ht6.70)."
  (let* ((n 500)
         (edges (cl-loop for i below (1- n) collect (list :from (format "n%d" i) :to (format "n%d" (1+ i)))))
         (component (list :type "graph" :edges edges))
         (max-lisp-eval-depth 1600))
    (should (= (length (agent-ui-graph-layout (plist-get (agent-ui-check "graph" component) :nodes) edges)) n))
    (should-not (string-search "max-lisp-eval-depth" (agent-ui-test-aue-draw component)))))

(ert-deftest agent-ui-components/graph-loops-and-cycles-shown ()
  "A self-loop drawn out into the corridor after its box; an edge going back
(a cycle) routed round through the corridors and a lane, back to the first
layer too: shown, crossing no box (they were lines under the boxes)."
  (dolist (component '((:type "graph" :nodes ("alpha" "beta") :edges (("alpha" "alpha") ("alpha" "beta")))
                     (:type "graph" :nodes ("alpha" "beta") :edges (("alpha" "beta") ("beta" "alpha")))
                     (:type "graph" :nodes ("a" "b" "c" "d") :edges (("a" "b") ("a" "c") ("b" "d") ("c" "d") ("d" "b")))))
    (let ((svg (agent-ui-test-aue-svg component 120)))
      (should-not (agent-ui-test-aue-crossings svg))))
  ;; The self-loop: past its box's end, not within it.
  (let* ((svg (agent-ui-test-aue-svg '(:type "graph" :nodes ("alpha" "beta") :edges (("alpha" "alpha") ("alpha" "beta"))) 120))
         (loop (progn (string-match "<path d=\"\\(M[^\"]*C[^\"]*\\)\"[^>]*marker-end" svg) (match-string 1 svg)))
         (xs (cl-loop for (x _y) on (mapcar #'string-to-number (split-string loop "[^-0-9.]+" t)) by #'cddr collect x)))
    (should (> (apply #'max xs) (+ (car xs) 10))))
  ;; Back to the first layer: it ends at that box's start, from a corridor before it.
  (let ((svg (agent-ui-test-aue-svg '(:type "graph" :nodes ("alpha" "beta") :edges (("alpha" "beta") ("beta" "alpha"))) 120)))
    (should (string-match-p "<path d=\"M[^\"]* L[^\"]* L[^\"]* L[^\"]* L[^\"]* L[^\"]*\"" svg))))

(ert-deftest agent-ui-components/graph-routed-labels-clear-of-boxes ()
  "A routed edge's label on its lane, a loop's beside it: neither on a box
(a skip edge's label sat on the node it skips, under its own label)."
  (dolist (component '((:type "graph" :nodes ("a" "b" "c") :edges (("a" "b") ("b" "c") (:from "a" :to "c" :label "skip")))
                     (:type "graph" :nodes ("a" "b") :edges (("a" "b") (:from "b" :to "a" :label "back")))
                     (:type "graph" :nodes ("a" "b") :edges ((:from "a" :to "a" :label "again") ("a" "b")))))
    (let* ((svg (agent-ui-test-aue-svg component 120))
           (name (seq-some (lambda (e) (and (agent-ui--plist-p e) (plist-get e :label))) (plist-get component :edges)))
           (boxes nil) (start 0))
      (while (string-match "<rect width=\"\\([0-9.]+\\)\" height=\"\\([0-9.]+\\)\" x=\"\\([0-9.-]+\\)\" y=\"\\([0-9.-]+\\)\"" svg start)
        (push (mapcar #'string-to-number (list (match-string 3 svg) (match-string 4 svg) (match-string 1 svg) (match-string 2 svg)))
              boxes)
        (setq start (match-end 0)))
      (should (string-match (format "y=\"\\([0-9.-]+\\)\" x=\"\\([0-9.-]+\\)\">%s<" name) svg))
      (let ((x (string-to-number (match-string 2 svg))) (y (string-to-number (match-string 1 svg))))
        (should-not (seq-some (lambda (b) (pcase-let ((`(,bx ,by ,bw ,bh) b))
                                            (and (< bx x (+ bx bw)) (< by y (+ by bh)))))
                              boxes))))))

(ert-deftest agent-ui-components/graph-edge-labels-whole ()
  "An edge's label between two layers: its corridor wide enough for it, and
drawn over the boxes (6 columns hid \"depends on\" but \"pends\" under them)."
  (let* ((svg (agent-ui-test-aue-svg '(:type "graph" :nodes ("parser" "checker")
                               :edges ((:from "parser" :to "checker" :label "depends on")))
                             120))
         (label-x (progn (string-match "x=\"\\([0-9.]+\\)\">depends on<" svg)
                         (string-to-number (match-string 1 svg))))
         (boxes (let ((all nil) (start 0))
                  (while (string-match "<rect width=\"\\([0-9.]+\\)\" height=\"[0-9.]+\" x=\"\\([0-9.]+\\)\"" svg start)
                    (push (cons (string-to-number (match-string 2 svg)) (string-to-number (match-string 1 svg))) all)
                    (setq start (match-end 0)))
                  (sort all (lambda (a b) (< (car a) (car b)))))))
    ;; ~8 px a character, centred: between parser's box's end and checker's start.
    (should (<= (+ (caar boxes) (cdar boxes)) (- label-x (* 0.5 8 10))))
    (should (<= (+ label-x (* 0.5 8 10)) (car (cadr boxes))))
    ;; Over the boxes: after them in the SVG.
    (should (> (string-search ">depends on<" svg) (string-search "<rect" svg)))))

(ert-deftest agent-ui-components/graph-down ()
  "Direction down: top to bottom (it was ignored, the same as right), its edges
crossing no box either."
  (let* ((right '(:type "graph" :nodes ("lexer" "parser" "codegen") :edges (("lexer" "parser") ("parser" "codegen"))))
         (down (append right '(:direction "down")))
         (svg (agent-ui-test-aue-svg down 120))
         (rects (let ((all nil) (start 0))
                  (while (string-match "<rect width=\"[0-9.]+\" height=\"[0-9.]+\" x=\"\\([0-9.]+\\)\" y=\"\\([0-9.]+\\)\"" svg start)
                    (push (cons (string-to-number (match-string 1 svg)) (string-to-number (match-string 2 svg))) all)
                    (setq start (match-end 0)))
                  (nreverse all))))
    (should-not (equal svg (agent-ui-test-aue-svg right 120)))
    ;; Each layer lower than the one before, at the same x.
    (should (< (cdr (nth 0 rects)) (cdr (nth 1 rects)) (cdr (nth 2 rects))))
    (should (= (car (nth 0 rects)) (car (nth 1 rects)))))
  (dolist (component '((:type "graph" :direction "down" :nodes ("x" "a" "b" "c" "m")
                      :edges (("x" "a") ("x" "m") ("m" "b") ("a" "b") ("b" "c") ("a" "c") ("m" "c")))
                     (:type "graph" :direction "down" :nodes ("alpha" "beta")
                      :edges (("alpha" "alpha") ("alpha" "beta") ("beta" "alpha")))))
    (should-not (agent-ui-test-aue-crossings (agent-ui-test-aue-svg component 120)))))

(ert-deftest agent-ui-components/graph-edges-into-their-heads ()
  "Each edge ends at its arrowhead's base, 9 px short of its target's box,
coming in along the head's axis: its last control point or turn on the
axis, a few pixels back (a curve drawn to the tip bent inside the head and
came out of its side; a routed edge turned 6 px before the tip, in it)."
  (dolist (down '(nil t))
    (let* ((svg (agent-ui-test-aue-svg (append '(:type "graph" :nodes ("a" "b" "c" "d" "e")
                                                 :edges (("a" "b") ("a" "c") ("a" "d") ("b" "e") ("a" "e") ("e" "a")))
                                               (and down '(:direction "down")))
                                       120))
           (boxes nil) (start 0) (ends 0))
      (while (string-match "<rect width=\"\\([0-9.]+\\)\" height=\"\\([0-9.]+\\)\" x=\"\\([0-9.-]+\\)\" y=\"\\([0-9.-]+\\)\"" svg start)
        (push (mapcar #'string-to-number (list (match-string 3 svg) (match-string 4 svg) (match-string 1 svg) (match-string 2 svg)))
              boxes)
        (setq start (match-end 0)))
      (setq start 0)
      (while (string-match "<path d=\"\\([^\"]+\\)\"[^>]*marker-end" svg start)
        (setq start (match-end 0))
        ;; The point before its end (a control point, a turn), its end.
        (pcase-let ((`(,px ,py ,ex ,ey) (last (mapcar #'string-to-number (split-string (match-string 1 svg) "[^-0-9.]+" t)) 4)))
          (cl-incf ends)
          (if down
              (should (and (= px ex) (>= (- ey py) 4)))
            (should (and (= py ey) (>= (- ex px) 4))))
          ;; Its target's box 9 px on, the end facing its middle.
          (should (seq-some (pcase-lambda (`(,x ,y ,w ,h))
                              (if down
                                  (and (< (abs (- y ey 9)) 0.15) (< x ex (+ x w)))
                                (and (< (abs (- x ex 9)) 0.15) (< y ey (+ y h)))))
                            boxes))))
      (should (= ends 6)))))

(ert-deftest agent-ui-components/graph-never-shrunk-unreadable ()
  "In the GUI a graph is shrunk to 0.6 at most: else laid out downwards
(no taller than the pane is wide), else drawn as text (an 11-node chain was
11 pixels high at 24 columns)."
  (let ((chain (list :type "graph" :nodes (mapcar (lambda (i) (format "step%d" i)) (number-sequence 1 11))
                     :edges (cl-loop for i from 1 below 11
                                     collect (list (format "step%d" i) (format "step%d" (1+ i))))))
        (two '(:type "graph" :edges (("a request handler" "the validation step")
                                     ("the validation step" "the database writer")))))
    (cl-flet ((drawn (component width)
                ;; (WIDTH HEIGHT VIEW-WIDTH VIEW-HEIGHT) of its image, or its text.
                (let ((text (agent-ui-render component (agent-ui-context :width width :graphic t
                                                                       :char-width 8 :line-height 16))))
                  (if-let* ((image (get-text-property 0 'display text))
                            (svg (plist-get (cdr image) :data)))
                      (progn (string-match "<svg width=\"\\([0-9]+\\)\" height=\"\\([0-9]+\\)\"[^>]*viewBox=\"0 0 \\([0-9]+\\) \\([0-9]+\\)\"" svg)
                             (mapcar (lambda (i) (string-to-number (match-string i svg))) '(1 2 3 4)))
                    (substring-no-properties text)))))
      (dolist (component (list chain two))
        (dolist (width (number-sequence 16 120 4))
          (let ((drawn (drawn component width)))
            (when (consp drawn)
              (should (>= (/ (float (nth 0 drawn)) (nth 2 drawn)) 0.6))))))
      ;; The chain: an image at 120, text at 24 and 40.
      (should (consp (drawn chain 120)))
      (should (string-prefix-p "step1  ─▶ step2\nstep2  ─▶ step3" (drawn chain 24)))
      (should (stringp (drawn chain 40)))
      ;; Two edges at 40: downwards (three layers of boxes two lines high,
      ;; a row of them at 120), not shrunk.
      (should (< (nth 1 (drawn two 120)) (* 4 16)))
      (let ((drawn (drawn two 40)))
        (should (consp drawn))
        (should (> (nth 1 drawn) (* 3 2 16)))
        (should (= (nth 0 drawn) (nth 2 drawn)))))))

(ert-deftest agent-ui-components/graph-listed-twice ()
  "A node listed twice is one, its later status kept; an edge listed twice,
once (each was drawn twice, the status lost)."
  (should (equal (agent-ui-test-aue-draw '(:type "graph" :nodes ("a" "a") :edges (("a" "b")))) "a ─▶ b\nb"))
  (let ((nodes (plist-get (agent-ui-check "graph" '(:type "graph" :nodes ("a" (:id "a" :status "error")))) :nodes)))
    (should (= (length nodes) 1))
    (should (eq (plist-get (car nodes) :status) 'error)))
  (should (equal (agent-ui-test-aue-draw '(:type "graph" :nodes ("a" "b") :edges (("a" "b") ("a" "b")))) "a ─▶ b\nb")))

(ert-deftest agent-ui-components/graph-labels-are-text ()
  "A node's or an edge's label that isn't text is refused, saying so (it
broke the drawing: \"stringp, 42\")."
  (should (string-match-p "node 1's label is text, not 42"
                          (agent-ui-test-aue-error '(:type "graph" :nodes ((:id "a" :label 42))))))
  (should (string-match-p "edge 1's label is text, not 7"
                          (agent-ui-test-aue-error '(:type "graph" :edges ((:from "a" :to "b" :label 7)))))))

(ert-deftest agent-ui-components/graph-skip-edges-cross-no-box ()
  "An edge skipping a layer goes round through the corridors between layers
and a lane beside the stacks, whatever its ends' places in them (from or to
a box not at a stack's edge, it went straight through the boxes there)."
  (dolist (component '((:type "graph" :nodes ("a" "b" "xxxx" "yyyy")
                      :edges (("a" "b") ("b" "xxxx") ("b" "yyyy") ("a" "yyyy")))
                     (:type "graph" :nodes ("r" "p" "q" "s" "z" "w")
                      :edges (("r" "p") ("r" "q") ("r" "s") ("p" "w") ("w" "z") ("q" "z") ("s" "z") ("q" "w")))
                     (:type "graph" :nodes ("a" "b" "c") :edges (("a" "b") ("b" "c") ("a" "c")))))
    (should-not (agent-ui-test-aue-crossings (agent-ui-test-aue-svg component 120)))))

(ert-deftest agent-ui-components/graph-layout ()
  (cl-flet ((layout (nodes edges)
              (agent-ui-graph-layout (mapcar (lambda (id) (list :id id)) nodes)
                                     (mapcar (lambda (e) (list :from (car e) :to (cadr e))) edges))))
    ;; By the longest path: codegen after checker, not beside it.
    (should (equal (layout '("lexer" "parser" "checker" "codegen")
                           '(("lexer" "parser") ("parser" "checker") ("parser" "codegen") ("checker" "codegen")))
                   '(("lexer") ("parser") ("checker") ("codegen"))))
    ;; A cycle: its edge back left out, no loop.
    (should (equal (layout '("a" "b" "c") '(("a" "b") ("b" "c") ("c" "a"))) '(("a") ("b") ("c"))))
    ;; Unconnected nodes: the first layer.
    (should (equal (layout '("x" "y") nil) '(("x" "y"))))
    ;; Ordered by their parents' places (fewer crossings).
    (should (equal (layout '("a" "b" "c" "d") '(("a" "d") ("b" "c")))
                   '(("a" "b") ("d" "c"))))))

(defun agent-ui-test-graph-order (component)
  "COMPONENT's texts from left to right in its SVG."
  (mapcar #'cdr
          (sort (mapcar (lambda (text) (cons (string-to-number (format "%s" (dom-attr text 'x))) (car (dom-children text))))
                        (dom-by-tag (agent-ui-test-aue-svg-dom component 400) 'text))
                (lambda (a b) (< (car a) (car b))))))

(ert-deftest agent-ui-components/graph-edges-back ()
  "An edge that says it goes back leaves its target before its source,
whichever is listed first, a node or a group, as text and in a picture."
  (let ((edges '(("build" "review") (:from "review" :to "build" :back t))))
    (dolist (component `((:type "graph" :nodes ("review" "build") :edges ,edges)
                         (:type "graph" :nodes ("build" "review") :edges ,edges)
                         ;; In a group, one of them a group of its own.
                         (:type "graph" :edges ,edges
                          :groups ((:id "flow" :nodes ("review") :groups ((:id "build" :nodes ("issue"))))))
                         ;; Between two groups' nodes.
                         (:type "graph" :edges (("b" "r") (:from "r" :to "b" :back t))
                          :groups ((:id "review" :nodes ("r")) (:id "build" :nodes ("b"))))))
      (let ((texts (mapcar (lambda (text) (string-remove-prefix "▾ " text)) (agent-ui-test-graph-order component))))
        (should (< (seq-position texts "build") (seq-position texts "review"))))
      (should (string-match-p "\\`\\(?:▾ flow\n\\)? *\\(?:▾ \\)?build" (agent-ui-test-aue-draw component)))))
  ;; A later step that returns work to one of two branches.
  (let ((nodes '((:id "a") (:id "b") (:id "c") (:id "d")))
        (edges '((:from "a" :to "b") (:from "a" :to "c") (:from "b" :to "d") (:from "c" :to "d"))))
    (should (equal (agent-ui-graph-layout nodes (append edges '((:from "d" :to "c" :back t)))) '(("a") ("b" "c") ("d")))))
  ;; False: as without it.  Its arrow is drawn all the same.
  (should (string-prefix-p "review" (agent-ui-test-aue-draw '(:type "graph" :nodes ("review" "build")
                                                              :edges (("build" "review")
                                                                      (:from "review" :to "build" :back :false))))))
  (should (string-match-p "review ─▶ build (changes)"
                          (agent-ui-test-aue-draw '(:type "graph" :edges (("build" "review")
                                                                          (:from "review" :to "build" :label "changes" :back t))))))
  (should (string-match-p "edge 1's back is true or false"
                          (agent-ui-test-aue-error '(:type "graph" :edges ((:from "a" :to "b" :back "yes")))))))

(defun agent-ui-test-graph-lines (component)
  "COMPONENT's edges in its SVG, in order: (DASHES HEAD) each."
  (cl-loop for path in (dom-by-tag (agent-ui-test-aue-svg-dom component 400) 'path)
           when (dom-attr path 'marker-end)
           collect (list (dom-attr path 'stroke-dasharray) (dom-attr path 'marker-end))))

(ert-deftest agent-ui-components/graph-edges-dashed ()
  "An edge whose line is dashed: dashed, its head hollow, in a picture; as
text its own arrow, on a line under the others'.  One without: as before."
  (let ((solid '(nil "url(#arrow)")) (dashed '("5 4" "url(#arrow-dashed)"))
        (edges '(("a" "b") (:from "a" :to "c" :label "starts" :line "dashed") (:from "b" :to "d" :line "solid"))))
    (should (equal (agent-ui-test-graph-lines `(:type "graph" :edges ,edges)) (list solid dashed solid)))
    (should (equal (agent-ui-test-aue-draw `(:type "graph" :edges ,edges)) "a ─▶ b\n  ╌▷ c (starts)\nb ─▶ d\nc\nd"))
    ;; Each head is there.
    (should (equal (mapcar (lambda (marker) (dom-attr marker 'id))
                           (dom-by-tag (agent-ui-test-aue-svg-dom `(:type "graph" :edges ,edges) 400) 'marker))
                   '("arrow" "arrow-dashed")))
    ;; Between groups, open and folded; to itself; back.
    (let ((flows '(:type "graph" :groups ((:id "g" :nodes ("a" "b")) (:id "h" :nodes ("c")))
                   :edges (("a" "b") (:from "b" :to "c" :line "dashed") (:from "a" :to "c" :line "dashed")))))
      (should (equal (agent-ui-test-graph-lines flows) (list solid dashed dashed)))
      (should (equal (agent-ui-test-aue-draw flows) "▾ g\n  a ─▶ b\n    ╌▷ h › c\n  b ╌▷ h › c\n▾ h\n  c"))
      (setq flows (append flows '(:folded ("g" "h"))))
      (should (equal (agent-ui-test-graph-lines flows) (list dashed)))
      (should (equal (agent-ui-test-aue-draw flows) "▸ g ╌▷ h\n▸ h")))
    (should (equal (agent-ui-test-graph-lines '(:type "graph" :edges (("a" "b") (:from "b" :to "a" :back t :line "dashed")
                                                                      (:from "a" :to "a" :line "dashed"))))
                   (list solid dashed dashed))))
  ;; One of each to the same node are two, the same one twice is one.
  (should (equal (agent-ui-test-aue-draw '(:type "graph" :edges (("a" "b") (:from "a" :to "b" :line "dashed")
                                                                 (:from "a" :to "b" :line "dashed"))))
                 "a ─▶ b\n  ╌▷ b\nb"))
  ;; To a node whose label is empty: its arrow all the same.
  (should (string-prefix-p "a ─▶ " (agent-ui-test-aue-draw '(:type "graph" :nodes ("a" (:id "b" :label "")) :edges (("a" "b"))))))
  ;; Wrapped, each kind under its own arrow.
  (should (equal (agent-ui-test-aue-draw '(:type "graph" :edges (("a" "one") ("a" "two") ("a" "three")
                                                                 (:from "a" :to "four" :line "dashed")
                                                                 (:from "a" :to "five" :line "dashed")))
                                         :width 14)
                 "a    ─▶ one,\n        two,\n        three\n     ╌▷ four,\n        five\none\ntwo\nthree\nfour\nfive"))
  (dolist (line '("dotted" 3 t :false))
    (should (string-match-p "edge 2's line is solid or dashed, not"
                            (agent-ui-test-aue-error `(:type "graph" :edges (("a" "b") (:from "a" :to "b" :line ,line))))))))

(ert-deftest agent-ui-components/graph-shapes ()
  "A diamond, a cycle, edges listed twice, nodes apart: laid out and drawn as
by the longest path to each node, a cycle's edge back left out."
  (pcase-dolist (`(,component ,layers ,text ,arrows)
                 '(((:type "graph" :nodes ("top" "left" "right" "bottom")
                     :edges (("top" "left") ("top" "right") ("left" "bottom") ("right" "bottom")))
                    (("top") ("left" "right") ("bottom"))
                    "top    ─▶ left, right\nleft   ─▶ bottom\nright  ─▶ bottom\nbottom"
                    4)
                   ((:type "graph" :nodes ("a" "b" "c" "d") :edges (("a" "b") ("b" "c") ("c" "a") ("c" "d")))
                    (("a") ("b") ("c") ("d"))
                    "a ─▶ b\nb ─▶ c\nc ─▶ a, d\nd"
                    4)
                   ((:type "graph" :nodes ("a" "b" "c")
                     :edges (("a" "b") ("b" "c") ("a" "b") (:from "b" :to "c" :label "x")
                             (:from "b" :to "c" :label "x") ("a" "c")))
                    (("a") ("b") ("c"))
                    "a ─▶ b, c\nb ─▶ c, c (x)\nc"
                    4)
                   ((:type "graph" :nodes ("p" "q" "x" "y" "lonely") :edges (("y" "x") ("p" "q")))
                    (("p" "y" "lonely") ("q" "x"))
                    "p      ─▶ q\ny      ─▶ x\nlonely\nq\nx"
                    2)))
    (let ((checked (agent-ui-check "graph" component)))
      (should (equal (agent-ui-graph-layout (plist-get checked :nodes) (plist-get checked :edges)) layers))
      (should (equal (agent-ui-test-aue-draw component) text))
      (should (= arrows (cl-count ?\n (replace-regexp-in-string "marker-end" "\n" (agent-ui-test-aue-svg component 120))))))))

(ert-deftest agent-ui-components/graph-work-linear ()
  "400 nodes and 3000 edges checked, laid out, drawn as text and in the GUI:
each node and edge looked at a few times, not once for every other one (the
layout and the drawings were O(V*E), the edges' de-duplication O(E^2): a
second a drawing)."
  (let* ((n 400) (m 3000)
         ;; At random (the same each time): mostly forward, a few back
         ;; (cycles), a few listed twice.
         (seed 1)
         (next (lambda () (setq seed (mod (+ (* seed 1103515245) 12345) 2147483648)) (mod (ash seed -8) n)))
         (edges (cl-loop for k below m
                         collect (let ((a (funcall next)) (b (funcall next)))
                                   (if (zerop (mod k 50))
                                       (list (format "n%d" (max a b)) (format "n%d" (min a b)))
                                     (list (format "n%d" (min a b)) (format "n%d" (max a b)))))))
         (component (list :type "graph" :nodes (cl-loop for i below n collect (format "n%d" i)) :edges edges))
         (looks 0) (compares 0))
    (cl-letf* ((get (symbol-function 'plist-get))
               (same (symbol-function 'equal))
               ((symbol-function 'plist-get)
                (lambda (plist prop &optional predicate)
                  ;; A node's or an edge's.
                  (when (memq (car-safe plist) '(:id :from)) (cl-incf looks))
                  (funcall get plist prop predicate)))
               ((symbol-function 'equal) (lambda (a b) (cl-incf compares) (funcall same a b))))
      (agent-ui-test-aue-draw component :width 80)
      ;; Too big for the pane: laid out twice, drawn as text.  In a pane wide
      ;; enough: the image.
      (agent-ui-render component (agent-ui-context :width 120 :graphic t :char-width 8 :line-height 16))
      (should (agent-ui-test-aue-svg component 20000)))
    ;; Some 40 times, a few drawings in all (it was some 3000 times).
    (should (< looks (* 100 (+ n m))))
    (should (< compares (* 10 (+ n m))))))

(ert-deftest agent-ui-components/graph-edges-capped ()
  "At most 10 times `agent-ui-max-rows' edges (nodes at most that), counted
once each: more refused, saying so (any number were laid out and drawn)."
  (let ((agent-ui-max-rows 5)
        (edges (lambda (k) (cl-loop for i below k collect (list :from "a" :to "b" :label (format "%d" i))))))
    (should (agent-ui-check "graph" (list :type "graph" :edges (append (funcall edges 50) (funcall edges 10)))))
    (should (string-match-p "at most 50 edges"
                            (agent-ui-test-aue-error (list :type "graph" :edges (funcall edges 51)))))))

(ert-deftest agent-ui-components/graph ()
  (let ((component '(:type "graph" :nodes ("lexer" "parser" (:id "checker" :status "error"))
                   :edges (("lexer" "parser") (:from "parser" :to "checker" :label "types") ("parser" "codegen")))))
    ;; codegen: a node only an edge names.
    (should (equal (agent-ui-test-aue-draw component)
                   (concat "lexer   ─▶ parser\n"
                           "parser  ─▶ checker (types), codegen\n"
                           "checker\n"
                           "codegen")))
    (should (eq (agent-ui-test-aue-face-at component "checker") 'agent-ui-error))
    ;; In the GUI: a box each, an arrow each, shrunk to the pane.
    (let ((svg (plist-get (cdr (get-text-property 0 'display (agent-ui-render component (agent-ui-context :width 20 :graphic t))))
                          :data)))
      (should (= 4 (cl-count ?\n (replace-regexp-in-string "<rect" "\n" svg))))
      (should (= 3 (cl-count ?\n (replace-regexp-in-string "marker-end" "\n" svg))))
      (should (string-match "<svg width=\"\\([0-9]+\\)\"" svg))
      (should (<= (string-to-number (match-string 1 svg)) 160))
      (should (string-match-p "viewBox=\"0 0 [0-9]+ [0-9]+\"" svg))))
  (should (equal (agent-ui-test-aue-draw '(:type "graph")) "no nodes")))

(ert-deftest agent-ui-components/graph-wrong ()
  (should (string-match-p "edge 1 must be" (agent-ui-test-aue-error '(:type "graph" :edges (("a"))))))
  (should (string-match-p "node 1 must be" (agent-ui-test-aue-error '(:type "graph" :nodes (3)))))
  (should (string-match-p "status is ok, error" (agent-ui-test-aue-error '(:type "graph" :nodes ((:id "a" :status "red"))))))
  (should (string-match-p "direction must be" (agent-ui-test-aue-error '(:type "graph" :direction "up")))))

;; ====== GROUPS ======

(defconst agent-ui-test-graph-flows
  '(:type "graph"
    :groups ((:id "alert" :label "alert" :nodes ((:id "a1" :label "investigate")))
             (:id "verify" :label "verify" :nodes ((:id "v1" :label "reproduce")))
             (:id "ticket" :label "ticket" :count 3
              :nodes ((:id "t0" :label "user: open it" :status "warning") (:id "t1" :label "build") (:id "t2" :label "review")
                      (:id "t3" :label "user: approve") (:id "t4" :label "publish") (:id "t5" :label "user: check")
                      (:id "t6" :label "ready")))
             (:id "change" :label "change"
              :nodes ((:id "w1" :label "build") (:id "w2" :label "review") (:id "w3" :label "user: decide") (:id "w4" :label "merge")))
             (:id "reading" :label "reading"
              :nodes ((:id "r1" :label "gather") (:id "r2" :label "read") (:id "r3" :label "report")
                      (:id "r4" :label "with the user") (:id "r5" :label "publish")))
             (:id "update" :label "update"
              :nodes ((:id "n1" :label "gather") (:id "n2" :label "check, fix") (:id "n3" :label "user: approve") (:id "n4" :label "close"))))
    :edges (("t0" "t1") ("t1" "t2") ("t2" "t3") (:from "t3" :to "t1" :label "changes") ("t3" "t4")
            (:from "t4" :to "t1" :label "conflict") ("t5" "t6")
            ("w1" "w2") (:from "w2" :to "w4" :label "all OK") (:from "w2" :to "w3" :label "anything else") ("w3" "w4")
            (:from "w3" :to "w1" :label "changes")
            ("r1" "r2") ("r2" "r3") ("r3" "r4") (:from "r4" :to "r1" :label "deeper") ("r4" "r5")
            ("n1" "n2") ("n2" "n3") ("n3" "n4")
            (:from "a1" :to "t0" :label "fix") (:from "a1" :to "v1" :label "verify") (:from "t4" :to "t5" :label "published")))
  "Six flows, a group each, with arrows between them.")

(defun agent-ui-test-graph-drawn (component width)
  "COMPONENT's SVG at WIDTH columns, read: (NODES GROUPS PATHS).
NODES and GROUPS: their boxes, (X Y W H).  PATHS: each edge's points."
  (let ((dom (agent-ui-test-aue-svg-dom component width)) (nodes nil) (groups nil))
    (dolist (rect (dom-by-tag dom 'rect))
      (let ((box (mapcar (lambda (k) (string-to-number (dom-attr rect k))) '(x y width height))))
        (pcase (dom-attr rect 'rx) ("6" (push box nodes)) ("8" (push box groups)))))
    (list (nreverse nodes) (nreverse groups)
          (cl-loop for path in (dom-by-tag dom 'path)
                   when (dom-attr path 'marker-end)
                   collect (agent-ui-test-graph-points (dom-attr path 'd))))))

(defun agent-ui-test-graph-texts (component)
  "The texts in COMPONENT's SVG."
  (mapcar (lambda (text) (car (dom-children text)))
          (dom-by-tag (agent-ui-test-aue-svg-dom component 400) 'text)))

(defun agent-ui-test-graph-points (d)
  "Points along path D (M, L and C, any mix of them)."
  (let ((at nil) (points nil) (start 0))
    (while (string-match "\\([MLC]\\)\\([-0-9., ]+\\)" d start)
      (setq start (match-end 0))
      (let* ((command (match-string 1 d))
             (ps (cl-loop for (x y) on (mapcar #'string-to-number (split-string (match-string 2 d) "[ ,]+" t)) by #'cddr
                          collect (cons x y)))
             (ps (pcase command ("C" ps) (_ (list (or at (car ps)) (car ps) (car ps)))))
             (from (or at (car ps))))
        (dotimes (i 41)
          (let* ((u (/ i 40.0)) (v (- 1 u)))
            (cl-flet ((mix (k) (+ (* v v v (funcall k from)) (* 3 v v u (funcall k (nth 0 ps)))
                                  (* 3 v u u (funcall k (nth 1 ps))) (* u u u (funcall k (nth 2 ps))))))
              (push (cons (mix #'car) (mix #'cdr)) points))))
        (setq at (car (last ps)))))
    (nreverse points)))

(defun agent-ui-test-graph-in-p (point box)
  "Whether POINT is in BOX, its border (2 px) aside."
  (pcase-let ((`(,x ,y ,w ,h) box))
    (and (< (+ x 2) (car point) (- (+ x w) 2)) (< (+ y 2) (cdr point) (- (+ y h) 2)))))

(ert-deftest agent-ui-components/graph-groups-six-flows ()
  "Six flows in one graph: six titled borders, each node in one, an arrow for
each edge, crossing no node; right or down."
  (dolist (direction '("right" "down"))
    (pcase-let* ((component (append agent-ui-test-graph-flows (list :direction direction)))
                 (`(,nodes ,groups ,paths) (agent-ui-test-graph-drawn component 400)))
      (should (= (length nodes) 22))
      (should (= (length groups) 6))
      (should (= (length paths) (length (plist-get component :edges))))
      (dolist (node nodes)
        (should (= 1 (cl-count-if (lambda (group) (and (agent-ui-test-graph-in-p (cons (nth 0 node) (nth 1 node)) group)
                                                       (agent-ui-test-graph-in-p (cons (+ (nth 0 node) (nth 2 node))
                                                                                       (+ (nth 1 node) (nth 3 node)))
                                                                                 group)))
                                  groups))))
      (dolist (path paths)
        (dolist (node nodes)
          (should-not (seq-some (lambda (p) (agent-ui-test-graph-in-p p node)) path))))
      (let ((texts (agent-ui-test-graph-texts component)))
        (dolist (title '("▾ alert" "▾ ticket" "▾ update")) (should (member title texts)))))))

(ert-deftest agent-ui-components/graph-groups-any-graph ()
  "Graphs at random, their groups nested, some folded, edges between any two
nodes or groups: each edge drawn, crossing no node's box, starting and
ending at one or at a group's border; no two nodes on each other."
  (let ((seed 3))
    (cl-flet ((rnd (n) (setq seed (mod (+ (* seed 1103515245) 12345) 2147483648)) (mod (ash seed -8) n)))
      (dotimes (_ 40)
        (let* ((ids (cl-loop for k below 12 collect (format "n%d" k)))
               (names (append ids '("g0" "g1" "g2" "g3" "g4")))
               (component
                (list :type "graph" :direction (nth (rnd 2) '("right" "down"))
                      :nodes (seq-take ids 3)
                      :groups `((:id "g0" :nodes ,(seq-subseq ids 3 6)
                                 :groups ((:id "g1" :nodes ,(seq-subseq ids 6 8) :groups ((:id "g2" :nodes ("n8"))))))
                                (:id "g3" :nodes ,(seq-subseq ids 9 12)) (:id "g4"))
                      :folded (cl-loop for g in '("g0" "g1" "g2" "g3" "g4") when (= 0 (rnd 4)) collect g)
                      :edges (cl-loop repeat (rnd 18) collect (list (nth (rnd 17) names) (nth (rnd 17) names)))))
               (view (agent-ui-graph--see (agent-ui-check "graph" component))))
          (pcase-let ((`(,nodes ,groups ,paths) (agent-ui-test-graph-drawn component 2000)))
            (should (= (length paths) (length (agent-ui-graph--view-edges view))))
            (should (= (+ (length nodes) (length groups)) (hash-table-count (agent-ui-graph--view-items view))))
            (dolist (path paths)
              (dolist (node nodes)
                (should-not (seq-some (lambda (p) (agent-ui-test-graph-in-p p node)) path)))
              (dolist (end (list (car path) (car (last path))))
                (should (seq-some (pcase-lambda (`(,x ,y ,w ,h))
                                    ;; Its head's length from it at most.
                                    (and (<= (- x 10) (car end) (+ x w 10)) (<= (- y 10) (cdr end) (+ y h 10))))
                                  (append nodes groups)))))
            (cl-loop for (a . others) on nodes do
                     (pcase-let ((`(,ax ,ay ,aw ,ah) a))
                       (dolist (b others)
                         (pcase-let ((`(,bx ,by ,bw ,bh) b))
                           (should (or (<= (+ ax aw) bx) (<= (+ bx bw) ax) (<= (+ ay ah) by) (<= (+ by bh) ay)))))))))))))

(ert-deftest agent-ui-components/graph-groups-folded ()
  "A folded group is one box, its count in it; its nodes' edges go to it, the
same ones once, those inside it gone; in a folded group, a group isn't seen."
  (let ((component '(:type "graph" :nodes ("x" "y")
                     :groups ((:id "g" :label "flow" :count 4 :nodes ("a" "b") :groups ((:id "h" :nodes ("c")))))
                     :edges (("x" "a") ("x" "b") ("a" "b") ("c" "y") (:from "b" :to "y" :label "ok") ("g" "g")))))
    (should (equal (agent-ui-test-aue-draw (append component '(:folded ("g" "h"))))
                   "x         ─▶ flow\n▸ flow  4 ─▶ y, y (ok), flow\ny"))
    (pcase-let ((`(,nodes ,groups ,paths) (agent-ui-test-graph-drawn (append component '(:folded ("g"))) 200)))
      (should (= (length nodes) 3))
      (should-not groups)
      (should (= (length paths) 4)))
    (should (member "▸ flow  4" (agent-ui-test-graph-texts (append component '(:folded ("g"))))))
    ;; The one inside alone; one that's gone is no error (an update left it out).
    (should (equal (agent-ui-test-aue-draw (append component '(:folded ("h" "gone"))))
                   (concat "x      ─▶ flow › a, flow › b\n"
                           "▾ flow ─▶ flow\n"
                           "  a   ─▶ b\n  ▸ h ─▶ y\n  b   ─▶ y (ok)\n"
                           "y")))))

(ert-deftest agent-ui-components/graph-groups-fold-in-a-canvas ()
  "RET on a group folds it, and again unfolds it; an update keeps it so."
  (agent-ui-test-aue-canvas
    (agent-ui-show '(:id "g" :type "graph" :nodes ("x")
                     :groups ((:id "flow" :label "ticket" :nodes ("a" "b"))) :edges (("a" "b") ("x" "b"))))
    (with-current-buffer canvas
      (agent-ui-test-aue-press "▾ ticket")
      (agent-ui--flush)
      (should (equal (plist-get (agent-ui-get "g") :folded) '("flow")))
      (should (string-search "x        ─▶ ticket\n▸ ticket" (buffer-string)))
      (agent-ui-update "g" '(:groups ((:id "flow" :label "ticket" :count 2 :nodes ("a" "b" "c")))
                             :edges (("a" "b") ("x" "c"))))
      (agent-ui--flush)
      (should (string-search "─▶ ticket\n▸ ticket  2" (buffer-string)))
      (agent-ui-test-aue-press "▸ ticket")
      (agent-ui--flush)
      (should-not (plist-get (agent-ui-get "g") :folded))
      (should (string-search "▾ ticket\n  a ─▶ b" (buffer-string))))))

(ert-deftest agent-ui-components/graph-groups-buttons-in-the-gui ()
  "Under the image, a button for each group seen; none in a still picture, nor
without groups (the image alone, as before)."
  (cl-flet ((drawn (component &rest ctx)
              (agent-ui-render component (apply #'agent-ui-context :width 200 :graphic t :char-width 8 :line-height 16 ctx))))
    (let* ((component '(:type "graph" :folded ("in")
                        :groups ((:id "out" :nodes ("a") :groups ((:id "in" :count 2 :nodes ("b")))) (:id "empty"))))
           (text (drawn component)))
      (should (equal (substring-no-properties text) "chart\n▾ out   ▸ in  2"))
      (should (get-text-property (string-search "in" text) 'agent-ui-action text))
      (should (= (length (get-text-property 0 'agent-ui-spots text)) 2))
      (should (equal (substring-no-properties (drawn component :still t)) "chart"))
      (should-not (get-text-property 0 'agent-ui-spots (drawn component :still t))))
    (let ((plain (drawn '(:type "graph" :nodes ("a") :edges (("a" "b"))))))
      (should (equal (substring-no-properties plain) "chart"))
      (should-not (get-text-property 0 'keymap plain)))))

(ert-deftest agent-ui-components/graph-groups-clicked ()
  "A click in the image on a folded group's box unfolds it, on an open one's
title folds it; elsewhere it's any click.  In a panel, whose image is cut in
slices a line high, each slice has them all, moved down with the image: Emacs
says where a click in a slice is in the whole image (taken from the slice's
top, a click low in it was on a spot of its top)."
  (agent-ui-test-aue-canvas
    (save-window-excursion
      (set-window-buffer nil canvas)
      (with-current-buffer canvas
        (let ((inhibit-read-only t))
          (goto-char (point-min))
          (insert (agent-ui--spots "x" (list (list 10 20 30 15 (lambda () 'pressed))) "help")))
        (cl-letf* (((symbol-function 'mouse-set-point) (lambda (&rest _) 'elsewhere))
                   (click (lambda (x y)
                            (agent-ui--spot-press
                             (list 'mouse-1 (list (selected-window) (point-min) '(0 . 0) 0 nil (point-min) '(0 . 0)
                                                  nil (cons x y) '(80 . 40)))))))
          (should (eq (funcall click 12 30) 'pressed))
          (should (eq (funcall click 12 40) 'elsewhere))
          (should (eq (funcall click 50 30) 'elsewhere))))))
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
            ((symbol-function 'imagep) #'always)
            ((symbol-function 'image-size) (lambda (&rest _) (cons 80 16))))
    (let* ((ctx (agent-ui-context :width 100 :graphic t :char-width 8 :line-height 16))
           (line (agent-ui--spots (agent-ui-chart--image (svg-create 80 40)) '((0 10 80 12 fold)) "help"))
           (slices (agent-ui-panel--sliced line ctx)))
      ;; 40 px in 3 lines, 4 above it.
      (should (= (length slices) 3))
      (should (equal (mapcar (lambda (s) (get-text-property 0 'agent-ui-spots s)) slices)
                     '(((0 14 80 12 fold)) ((0 14 80 12 fold)) ((0 14 80 12 fold))))))))

(ert-deftest agent-ui-components/graph-groups-appended ()
  "A group, or a node in one, appended again changes it, in its group still."
  (agent-ui-test-aue-canvas
    (agent-ui-show '(:id "g" :type "graph" :groups ((:id "flow" :nodes ((:id "a" :status "active")) :groups ((:id "sub" :nodes ("b")))))))
    (agent-ui-append "g" '(:nodes ((:id "a" :status "ok")) :groups ((:id "flow" :count 5 :nodes ("c")) (:id "sub" :status "error"))))
    (let ((props (agent-ui-check "graph" (agent-ui-get "g" :canvas canvas))))
      (should (equal (mapcar (lambda (n) (list (plist-get n :id) (plist-get n :status) (plist-get n :in))) (plist-get props :nodes))
                     '(("a" ok "flow") ("b" none "sub") ("c" none "flow"))))
      (should (equal (mapcar (lambda (g) (list (plist-get g :id) (plist-get g :count) (plist-get g :status) (plist-get g :in)))
                             (plist-get props :groups))
                     '(("flow" 5 none nil) ("sub" nil error "flow")))))))

(ert-deftest agent-ui-components/graph-groups-fit-the-width ()
  "As text, every line within the width, whatever its depth."
  (dolist (width '(16 24 40 80))
    (dolist (line (split-string (agent-ui-test-aue-draw agent-ui-test-graph-flows :width width) "\n"))
      (should (<= (string-width line) width)))))

(ert-deftest agent-ui-components/graph-groups-wrong ()
  (cl-flet ((wrong (pattern &rest props)
              (should (string-match-p pattern (agent-ui-test-aue-error (append '(:type "graph") props))))))
    (wrong "group 1 must be" :groups '("a"))
    (wrong "group 1\\.1 must be" :groups '((:id "a" :groups ((:label "x")))))
    (wrong "group 1 has \"color\": a group has id, label, status, count, nodes, groups" :groups '((:id "a" :color "red")))
    (wrong "group 1's node 2 must be a name" :groups '((:id "a" :nodes ("x" 3))))
    (wrong "group 1's count is a number" :groups '((:id "a" :count "3")))
    (wrong "group 1's nodes must be a list" :groups '((:id "a" :nodes "x")))
    (wrong "group 1's status is ok" :groups '((:id "a" :status "red")))
    (wrong "x is in two groups, a and b" :groups '((:id "a" :nodes ("x")) (:id "b" :nodes ("x"))))
    (wrong "a is both a node and a group" :nodes '("a") :groups '((:id "a")))
    (wrong "group a is in itself" :groups '((:id "a" :groups ((:id "a")))))
    (wrong "groups 5 deep: 4 at most"
           :groups '((:id "a" :groups ((:id "b" :groups ((:id "c" :groups ((:id "d" :groups ((:id "e")))))))))))
    (wrong "folded must be a list of groups' ids" :folded '(3))))

;; ====== ITS EDGES' LABELS ======

(defun agent-ui-test-graph-labels (component width)
  "COMPONENT's SVG at WIDTH columns, its edges' labels read.
As (LABELS PATHS BOXES SIZE).  LABELS: each
\(TEXT BOX FILL), BOX the text's (X Y W H), from its anchor and 8 px a
character.  PATHS: each edge's points.  BOXES: its nodes'.  SIZE: the
image's (W . H), not shrunk."
  (let* ((dom (agent-ui-test-aue-svg-dom component width))
         (labels nil) (plate nil))
    ;; Each label's text comes right after its plate.
    (dolist (child (dom-children dom))
      (cond ((equal (dom-attr child 'class) "plate") (setq plate t))
            (plate
             (let* ((text (car (dom-children child))) (w (* 8.0 (length text)))
                    (x (string-to-number (dom-attr child 'x))) (y (string-to-number (dom-attr child 'y))))
               (setq plate nil)
               (push (list text
                           (list (pcase (dom-attr child 'text-anchor) ("middle" (- x (/ w 2))) ("end" (- x w)) (_ x))
                                 (- y 10) w 12)
                           (dom-attr child 'fill))
                     labels)))))
    (pcase-let ((`(,nodes ,_ ,paths) (agent-ui-test-graph-drawn component width))
                (`(,_ ,_ ,w ,h) (mapcar #'string-to-number (split-string (or (dom-attr dom 'viewBox) (dom-attr dom 'viewbox))))))
      (list (nreverse labels) paths nodes (cons w h)))))

(defun agent-ui-test-graph-gap (point box)
  "How far POINT is from BOX, in pixels (0: in it)."
  (pcase-let ((`(,x ,y ,w ,h) box))
    (max 0 (- x (car point)) (- (car point) (+ x w)) (- y (cdr point)) (- (cdr point) (+ y h)))))

(defun agent-ui-test-graph-apart-p (a b)
  "Whether boxes A and B don't meet."
  (pcase-let ((`(,ax ,ay ,aw ,ah) a) (`(,bx ,by ,bw ,bh) b))
    (or (<= (+ ax aw) bx) (<= (+ bx bw) ax) (<= (+ ay ah) by) (<= (+ by bh) ay))))

(defun agent-ui-test-graph-check-labels (component width)
  "Check COMPONENT's edges' labels in its image at WIDTH columns.
Each whole in the image, on no box, no other label and no line, an edge's
line right beside it: its own the nearest."
  (pcase-let* ((`(,labels ,paths ,boxes (,w . ,h)) (agent-ui-test-graph-labels component width))
               (edges (plist-get component :edges))
               (named (cl-remove-if-not (lambda (e) (and (agent-ui--plist-p e) (plist-get e :label))) edges)))
    (should (equal (sort (mapcar #'car labels) #'string<)
                   (sort (mapcar (lambda (e) (plist-get e :label)) named) #'string<)))
    (should (= (length paths) (length edges)))
    (cl-loop
     for ((text box) . others) on labels do
     (pcase-let ((`(,bx ,by ,bw ,bh) box))
       (ert-info ((format "%S at %d columns, %s" text width (plist-get component :direction)))
         (should (and (>= bx 0) (>= by 0) (<= (+ bx bw) w) (<= (+ by bh) h)))
         (dolist (other (append boxes (mapcar #'cadr others)))
           (should (agent-ui-test-graph-apart-p box other)))
         (let ((gaps (mapcar (lambda (path) (apply #'min (mapcar (lambda (p) (agent-ui-test-graph-gap p box)) path))) paths))
               ;; Another edge may have the same label.
               (own (cl-loop for e in edges for i from 0
                             when (and (agent-ui--plist-p e) (equal (plist-get e :label) text)) collect i)))
           (should (> (apply #'min gaps) 0))
           (should (<= (apply #'min gaps) 12))
           (should (= (apply #'min gaps) (apply #'min (mapcar (lambda (i) (nth i gaps)) own))))))))))

(defconst agent-ui-test-graph-back
  '(:type "graph" :nodes ("builder" "reviewer" "you" "publish")
    :edges (("builder" "reviewer") ("reviewer" "you") (:from "you" :to "publish" :label "approved")
            (:from "you" :to "builder" :label "changes asked") (:from "publish" :to "builder" :label "conflict, red")))
  "Labelled edges out of one node, and back to an earlier one.")

(defconst agent-ui-test-graph-fan
  '(:type "graph" :nodes ("review" "merge" "decide" "build" "a longer one")
    :edges ((:from "review" :to "merge" :label "all OK") (:from "review" :to "decide" :label "anything else")
            (:from "review" :to "build" :label "changes asked") (:from "review" :to "a longer one" :label "x")
            (:from "decide" :to "merge" :label "go on") (:from "decide" :to "decide" :label "again")
            (:from "build" :to "review" :label "sent back")))
  "A node with labelled edges to several, a loop, one past a layer, one back.")

(ert-deftest agent-ui-components/graph-edge-labels-clear ()
  "Each edge's label is whole in the image, beside its own arrow, with no line
through it, on no box: right, down, and in a narrow pane (those of edges back
to an earlier node were over other arrows, and cut at the left edge)."
  (dolist (direction '("right" "down"))
    (dolist (width '(120 36))
      (agent-ui-test-graph-check-labels (append agent-ui-test-graph-back (list :direction direction)) width))
    (agent-ui-test-graph-check-labels (append agent-ui-test-graph-fan (list :direction direction)) 120)
    ;; Two into one node: beside their starts.
    (agent-ui-test-graph-check-labels
     (list :type "graph" :direction direction
           :edges '((:from "a" :to "c" :label "from the first") (:from "b" :to "c" :label "from the second"))) 120)))

(ert-deftest agent-ui-components/graph-edge-labels-back-many ()
  "Many labelled edges back, or past layers: each label on a lane of its own."
  (dolist (direction '("right" "down"))
    (agent-ui-test-graph-check-labels
     (list :type "graph" :direction direction
           :edges '(("a" "b") ("b" "c") ("c" "d") ("d" "e")
                    (:from "c" :to "a" :label "back one") (:from "d" :to "b" :label "back two") (:from "e" :to "a" :label "back three")
                    (:from "a" :to "e" :label "ahead")))
     400)))

(ert-deftest agent-ui-components/graph-edge-labels-both-ends-shared ()
  "Edges sharing both their ends with others: each label on its edge's middle,
at a place of its own along, a plate under it."
  (dolist (direction '("right" "down"))
    (pcase-let* ((component (list :type "graph" :direction direction
                                  :edges (cl-loop for from in '("a" "b") append
                                                  (cl-loop for to in '("c" "d")
                                                           collect (list :from from :to to :label (format "%s to %s" from to))))))
                 (`(,labels ,paths ,boxes (,w . ,h)) (agent-ui-test-graph-labels component 200)))
      (should (= (length labels) 4))
      (cl-loop for ((_ box) . others) on labels for path in paths do
               (pcase-let ((`(,bx ,by ,bw ,bh) box))
                 (should (and (>= bx 0) (>= by 0) (<= (+ bx bw) w) (<= (+ by bh) h))))
               (dolist (other (append boxes (mapcar #'cadr others)))
                 (should (agent-ui-test-graph-apart-p box other)))
               (should (seq-some (lambda (p) (agent-ui-test-graph-in-p p box)) path))))))

(ert-deftest agent-ui-components/graph-edge-labels-same-line ()
  "Two edges between the same nodes are one line: their labels together."
  (pcase-let ((`(,labels ,paths . ,_)
               (agent-ui-test-graph-labels
                '(:type "graph" :edges ((:from "a" :to "b" :label "x") (:from "a" :to "b" :label "y") ("a" "b"))) 120)))
    (should (equal (mapcar #'car labels) '("x, y")))
    (should (= (length paths) 3)))
  ;; A node's loops too.
  (should (equal (mapcar #'car (car (agent-ui-test-graph-labels
                                     '(:type "graph" :edges ((:from "a" :to "a" :label "x") (:from "a" :to "a" :label "y"))) 120)))
                 '("x, y"))))

(ert-deftest agent-ui-components/graph-edge-labels-readable ()
  "An edge's label contrasts with the background, more than its line does (it
was in the lines' colour, faint)."
  (cl-letf (((symbol-function 'agent-ui-chart--color) (lambda (face) (if (eq face 'default) "#ffffff" "#555555")))
            ((symbol-function 'face-background) (lambda (&rest _) "#000000")))
    (dolist (label (car (agent-ui-test-graph-labels agent-ui-test-graph-back 120)))
      (should (> (apply #'min (color-name-to-rgb (nth 2 label))) 0.7)))))

(ert-deftest agent-ui-components/graph-edge-labels-in-the-image ()
  "Down, a label of an edge into a nested group's node, by the image's right
edge, is before its line: whole."
  (pcase-let ((`(,labels ,_ ,_ (,w . ,_))
               (agent-ui-test-graph-labels
                '(:type "graph" :direction "down" :nodes ("n0" "n1" "n2")
                  :groups ((:id "g0" :nodes ("n3" "n4" "n5") :groups ((:id "g1" :nodes ("n6" "n7") :groups ((:id "g2" :nodes ("n8"))))))
                           (:id "g3" :nodes ("n9" "n10" "n11")))
                  :edges ((:from "n11" :to "g1" :label "anything else") (:from "n6" :to "n7" :label "anything else")
                          (:from "n1" :to "g0" :label "red")))
                400)))
    (should (= (length labels) 3))
    (pcase-dolist (`(,_ (,x ,_ ,width ,_) ,_) labels)
      (should (and (>= x 0) (<= (+ x width) w))))))

(ert-deftest agent-ui-components/graph-edge-labels-in-groups ()
  "In and between groups, and from a group to what it holds and back: right
and down, each label whole, beside or on its own arrow, on no node."
  (dolist (direction '("right" "down"))
    (agent-ui-test-graph-check-labels (append agent-ui-test-graph-flows (list :direction direction)) 400)
    (pcase-let* ((component (list :type "graph" :direction direction :groups '((:id "g" :nodes ("a" "b")))
                                  :edges '(("a" "b") (:from "g" :to "a" :label "starts") (:from "b" :to "g" :label "is done"))))
                 (`(,labels ,paths ,boxes (,w . ,h)) (agent-ui-test-graph-labels component 200)))
      (should (= (length labels) 2))
      (cl-loop for (_ box) in labels for path in (cdr paths) do
               (pcase-let ((`(,bx ,by ,bw ,bh) box))
                 (should (and (>= bx 0) (>= by 0) (<= (+ bx bw) w) (<= (+ by bh) h))))
               (dolist (node boxes) (should (agent-ui-test-graph-apart-p box node)))
               (should (seq-some (lambda (p) (agent-ui-test-graph-in-p p box)) path))))))

;;; agent-ui-graph-tests.el ends here
