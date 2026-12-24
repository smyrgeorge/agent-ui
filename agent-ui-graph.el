;;; agent-ui-graph.el --- The graph component  -*- lexical-binding: t; -*-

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

;; Agent UI's graph: nodes and edges.
;;
;; NODES (names, or {"id", "label", "status"}) and EDGES ([from, to], or
;; {"from", "to", "label"}); a node only an edge names is one too.  Laid out
;; by itself (no Graphviz): in layers by the longest path to each node (a
;; cycle's edge back ignored for that), each layer's nodes ordered by their
;; parents' places.  In the GUI, an SVG: boxes, curved arrows, left to right
;; (or down); shrunk to the pane's width.  As text, each node's arrows, layer
;; by layer.  STATUS ok, error, warning, active colours a node.
;;
;;   lexer   ─▶ parser
;;   parser  ─▶ checker, codegen
;;   checker ─▶ codegen
;;
;; GROUPS ({"id", "label", "status", "count", "nodes", "groups"}) hold nodes
;; and other groups: a titled border round them, each laid out by itself, then
;; as one box among those beside it.  FOLDED, the groups shown as one box, the
;; edges of what they hold going to it.  As text, what a group holds is under
;; its label:
;;
;;   ▾ ticket
;;     build   ─▶ review
;;     review  ─▶ alert › look
;;   ▸ docs  3 ─▶ ticket › build

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(autoload 'dom-node "dom")
(autoload 'svg--append "svg")
(autoload 'svg-create "svg")
(autoload 'svg-rectangle "svg")
(require 'agent-ui-core)
(require 'agent-ui-progress)
(require 'agent-ui-chart)

(declare-function agent-ui-update "agent-ui-canvas")

(defconst agent-ui-graph--statuses
  '((none nil) (ok agent-ui-success) (error agent-ui-error) (warning agent-ui-warning) (active agent-ui-accent))
  "Each status: its face.")

(defconst agent-ui-graph--max-depth 4
  "How deep groups nest.")

;; ====== CHECKING ======

(defun agent-ui-graph--checked-item (item keys where)
  "Return ITEM, a node or a group, as (:id :label :status), checked.
KEYS are those it may have, WHERE names it in an error (\"node 2\")."
  (cl-loop for (k _) on item by #'cddr
           unless (memq k keys)
           do (agent-ui--fail "graph: %s has %s: a %s has %s" where
                              (agent-ui--show-value (substring (symbol-name k) 1))
                              (if (memq :nodes keys) "group" "node")
                              (mapconcat (lambda (key) (substring (symbol-name key) 1)) keys ", ")))
  (let ((label (plist-get item :label))
        (status (let ((s (plist-get item :status))) (if (stringp s) (intern-soft s) (or s 'none)))))
    (unless (or (null label) (stringp label))
      (agent-ui--fail "graph: %s's label is text, not %s" where (agent-ui--show-value label)))
    (unless (assq status agent-ui-graph--statuses)
      (agent-ui--fail "graph: %s's status is ok, error, warning, active or none" where))
    (list :id (plist-get item :id) :label (or label (plist-get item :id)) :status status)))

(defun agent-ui-graph--checked-node (node where)
  "Return NODE (a name, or a plist) as a plist, checked.
WHERE names it in an error."
  (cond
   ((and (stringp node) (not (string-blank-p node))) (list :id node :label node :status 'none))
   ((and (agent-ui--plist-p node) (stringp (plist-get node :id)))
    (agent-ui-graph--checked-item node '(:id :label :status) where))
   (t (agent-ui--fail "graph: %s must be a name, or {\"id\": ..., \"label\": ...}" where))))

(defun agent-ui-graph--checked-groups (groups parent where depth)
  "Return GROUPS and what they hold, checked: (GROUPS . NODES), flat lists.
Each has the group it's in, :in (PARENT for GROUPS).  WHERE goes before a
group's number in an error (\"group 2.\"); DEPTH is how deep they are (1:
in none)."
  (when (and groups (> depth agent-ui-graph--max-depth))
    (agent-ui--fail "graph: groups %d deep: %d at most" depth agent-ui-graph--max-depth))
  (let ((all nil) (nodes nil))
    (cl-loop
     for group in groups for i from 1
     for name = (format "%s%d" where i)
     do (unless (and (agent-ui--plist-p group) (stringp (plist-get group :id))
                     (not (string-blank-p (plist-get group :id))))
          (agent-ui--fail "graph: %s must be {\"id\": ..., \"label\": ..., \"nodes\": [...]}" name))
     (let ((checked (agent-ui-graph--checked-item group '(:id :label :status :count :nodes :groups) name))
           (id (plist-get group :id))
           (count (plist-get group :count)))
       (unless (or (null count) (numberp count))
         (agent-ui--fail "graph: %s's count is a number, not %s" name (agent-ui--show-value count)))
       (dolist (key '(:nodes :groups))
         (let ((held (plist-get group key)))
           (unless (and (proper-list-p held) (not (agent-ui--plist-p held)))
             (agent-ui--fail "graph: %s's %s must be a list" name (substring (symbol-name key) 1)))))
       (push (append checked (list :count count :in parent)) all)
       (cl-loop for node in (plist-get group :nodes) for j from 1
                do (push (append (agent-ui-graph--checked-node node (format "%s's node %d" name j)) (list :in id))
                         nodes))
       (pcase-let ((`(,inner . ,its) (agent-ui-graph--checked-groups (plist-get group :groups) id
                                                                     (concat name ".") (1+ depth))))
         (setq all (nconc (nreverse inner) all)
               nodes (nconc (nreverse its) nodes)))))
    (cons (nreverse all) (nreverse nodes))))

(defun agent-ui-graph--merged (items)
  "Return ITEMS (nodes, or groups) as (ITEMS . CELLS), each once.
One listed twice is one, its later status, label and count taking over (it
was drawn twice, its status lost), in the group it was in.  CELLS: a table
of each's cons cell in ITEMS, by id (a scan of those before was O(n^2))."
  (let ((merged nil) (cells (make-hash-table :test #'equal)))
    (dolist (item items)
      (let* ((id (plist-get item :id))
             (cell (gethash id cells)))
        (if (not cell)
            (puthash id (push item merged) cells)
          (let* ((old (car cell)) (was (plist-get old :in)) (in (plist-get item :in)))
            (when (and was in (not (equal was in)))
              (agent-ui--fail "graph: %s is in two groups, %s and %s" id was in))
            (setcar cell (list :id id
                               :label (if (equal (plist-get item :label) id) (plist-get old :label)
                                        (plist-get item :label))
                               :status (if (eq (plist-get item :status) 'none) (plist-get old :status)
                                         (plist-get item :status))
                               :count (or (plist-get item :count) (plist-get old :count))
                               :in (or was in)))))))
    (cons (nreverse merged) cells)))

(defun agent-ui-graph--check-nesting (groups cells)
  "Signal an error if one of GROUPS is in itself, or too deep.
CELLS is their table (`agent-ui-graph--merged').  One listed twice, the
second time in another, may be."
  (dolist (group groups)
    (cl-loop for in = (plist-get group :in) then (plist-get (car (gethash in cells)) :in)
             for depth from 2
             while in
             do (when (equal in (plist-get group :id))
                  (agent-ui--fail "graph: group %s is in itself" in))
             (when (> depth agent-ui-graph--max-depth)
               (agent-ui--fail "graph: groups %d deep: %d at most" depth agent-ui-graph--max-depth)))))

(defun agent-ui-graph--once (edges)
  "Return EDGES, one listed twice once."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-loop for e in edges
             unless (gethash e seen) collect (puthash e e seen))))

(defun agent-ui-graph--check (props)
  "Signal an error unless PROPS describe a valid graph.
Its groups and all their nodes are returned as two flat lists, each with the
group it's in, :in."
  (pcase-let*
      ((`(,groups . ,grouped) (agent-ui-graph--checked-groups (plist-get props :groups) nil "group " 1))
       (`(,groups . ,group-cells) (agent-ui-graph--merged groups))
       ;; The groups' nodes first: a node's status in NODES (one appended)
       ;; takes over the one given in its group.
       (`(,nodes . ,cells)
        (agent-ui-graph--merged
         (nconc grouped
                (cl-loop for n in (plist-get props :nodes) for i from 1
                         collect (agent-ui-graph--checked-node n (format "node %d" i))))))
       (edges (cl-loop for e in (plist-get props :edges)
                       for i from 1
                       collect (cond
                                ((and (listp e) (not (agent-ui--plist-p e)) (= (length e) 2) (cl-every #'stringp e))
                                 (list :from (car e) :to (cadr e)))
                                ((and (agent-ui--plist-p e) (stringp (plist-get e :from)) (stringp (plist-get e :to)))
                                 (let ((label (plist-get e :label)))
                                   (unless (or (null label) (stringp label))
                                     (agent-ui--fail "graph: edge %d's label is text, not %s" i (agent-ui--show-value label))))
                                 (list :from (plist-get e :from) :to (plist-get e :to) :label (plist-get e :label)))
                                (t (agent-ui--fail "graph: edge %d must be [from, to], or {\"from\", \"to\", \"label\"}" i)))))
       (edges (agent-ui-graph--once edges)))
    (agent-ui-graph--check-nesting groups group-cells)
    (dolist (group groups)
      (when (gethash (plist-get group :id) cells)
        (agent-ui--fail "graph: %s is both a node and a group" (plist-get group :id))))
    (unless (cl-every #'stringp (plist-get props :folded))
      (agent-ui--fail "graph: folded must be a list of groups' ids"))
    ;; Nodes only edges name.
    (let ((more nil))
      (dolist (e edges)
        (dolist (id (list (plist-get e :from) (plist-get e :to)))
          (unless (or (gethash id cells) (gethash id group-cells))
            (puthash id t cells)
            (push (list :id id :label id :status 'none) more))))
      (setq nodes (nconc nodes (nreverse more))))
    (when (> (+ (length nodes) (length groups)) agent-ui-max-rows)
      (agent-ui--fail "graph: at most %d nodes%s" agent-ui-max-rows (if groups ", its groups counted" "")))
    (when (> (length edges) (* 10 agent-ui-max-rows))
      (agent-ui--fail "graph: at most %d edges" (* 10 agent-ui-max-rows)))
    (plist-put (plist-put (plist-put props :nodes nodes) :edges edges) :groups groups)))

;; ====== WHAT'S SEEN ======
;; A folded group is one item, what it holds not seen.  Each group's own items
;; are laid out by themselves, so an edge is also one between two of them: the
;; ones its ends are in, in the innermost group holding both.

(cl-defstruct (agent-ui-graph--view (:constructor agent-ui-graph--make-view))
  "What's seen of a graph, its folded groups one box each.
ITEMS: the nodes and groups seen, by id.  EDGES: the edges between them.
By group (nil: outside any): HELD, the ids it holds itself, in order;
WITHIN, the edges between two of those; CROSSING, those going through its
border, each (ID . out) or (ID . in), ID the one it holds that the edge
leaves or enters.  GROUPED: whether there are groups."
  items edges held within crossing grouped)

(defun agent-ui-graph--open-p (item)
  "Whether ITEM is a group drawn round what it holds."
  (eq (plist-get item :kind) 'open))

(defun agent-ui-graph--name (item)
  "ITEM's label as drawn.
A group's after its fold's arrow, a folded one's count after it."
  (let ((label (plist-get item :label)) (count (plist-get item :count)))
    (pcase (plist-get item :kind)
      ('open (concat "▾ " label))
      ('folded (concat "▸ " label (if count (concat "  " (agent-ui-format-number count)) "")))
      (_ label))))

(defun agent-ui-graph--above (id items)
  "The groups of ITEMS that ID is in, its own first; nil (none), the last."
  (let ((in (plist-get (gethash id items) :in)))
    (cons in (and in (agent-ui-graph--above in items)))))

(defun agent-ui-graph--climb (id above group)
  "The way from ID up to GROUP, ABOVE the groups it's in: (OWN . CROSSED).
OWN: what GROUP holds itself that ID is in, or is.  CROSSED: the groups
left on the way, innermost first, each (GROUP . WHAT-IT-HOLDS-ITSELF)."
  (let ((crossed nil))
    (while (not (equal (car above) group))
      (push (cons (car above) id) crossed)
      (setq id (pop above)))
    (cons id (nreverse crossed))))

(defun agent-ui-graph--way (edge items)
  "EDGE's way between ITEMS: (GROUP FROM TO OUT IN).
GROUP: the innermost holding both its ends (nil: none does).  FROM and TO:
what GROUP holds itself that they're in, or are; nil for GROUP itself (an
edge between a group and something in it).  OUT and IN: the groups it
leaves and enters below GROUP, as `agent-ui-graph--climb' has them."
  (let* ((from (plist-get edge :from)) (to (plist-get edge :to))
         (over-from (agent-ui-graph--above from items))
         (over-to (agent-ui-graph--above to items))
         (group (cond ((equal from to) (car over-from))
                      ((member from over-to) from)
                      ((member to over-from) to)
                      (t (seq-find (lambda (g) (member g over-to)) over-from))))
         (out (and (or (equal from to) (not (equal from group))) (agent-ui-graph--climb from over-from group)))
         (in (and (or (equal from to) (not (equal to group))) (agent-ui-graph--climb to over-to group))))
    (list group (car out) (car in) (cdr out) (cdr in))))

(defun agent-ui-graph--see (props)
  "What's seen of PROPS' graph: an `agent-ui-graph--view'.
An edge of a node in a folded group goes to the group's box; one inside it
isn't seen; two the same then, once."
  (let ((nodes (plist-get props :nodes))
        (groups (plist-get props :groups))
        (edges (plist-get props :edges))
        (folded (plist-get props :folded))
        (all (make-hash-table :test #'equal))
        (held (make-hash-table :test #'equal))
        (within (make-hash-table :test #'equal)))
    (dolist (item nodes) (puthash (plist-get item :id) item all))
    (if (null groups)
        (progn
          (puthash nil (mapcar (lambda (n) (plist-get n :id)) nodes) held)
          (puthash nil edges within)
          (agent-ui-graph--make-view :items all :edges edges :held held :within within
                                     :crossing (make-hash-table :test #'equal)))
      (let ((items (make-hash-table :test #'equal))
            (crossing (make-hash-table :test #'equal))
            (full (make-hash-table :test #'equal)))
        (dolist (item groups) (puthash (plist-get item :id) item all))
        (dolist (item (append nodes groups)) (puthash (plist-get item :in) t full))
        (cl-flet ((seen (id)
                    ;; The outermost folded group ID is in, or is; else ID.
                    (let ((seen id))
                      (while id
                        (when (member id folded) (setq seen id))
                        (setq id (plist-get (gethash id all) :in)))
                      seen))
                  (see (item kind)
                    (let ((id (plist-get item :id)))
                      (puthash id (append (list :id id :kind kind) item) items)
                      (push id (gethash (plist-get item :in) held)))))
          (dolist (node nodes)
            (when (equal (seen (plist-get node :id)) (plist-get node :id))
              (see node 'node)))
          (dolist (group groups)
            (let ((id (plist-get group :id)))
              (when (equal (seen id) id)
                (see group (cond ((not (gethash id full)) 'empty)
                                 ((member id folded) 'folded)
                                 (t 'open))))))
          (setq edges (agent-ui-graph--once
                       (cl-loop for e in edges
                                for from = (seen (plist-get e :from))
                                for to = (seen (plist-get e :to))
                                ;; Inside a folded group; the group's own loop is seen.
                                unless (and (equal from to)
                                            (not (and (equal from (plist-get e :from)) (equal to (plist-get e :to)))))
                                collect (list :from from :to to :label (plist-get e :label))))))
        (dolist (e edges)
          (pcase-let ((`(,group ,from ,to ,out ,in) (agent-ui-graph--way e items)))
            (cond ((not from) (push (cons to 'in) (gethash group crossing)))
                  ((not to) (push (cons from 'out) (gethash group crossing)))
                  (t (push (list :from from :to to :label (plist-get e :label)) (gethash group within))))
            (pcase-dolist (`(,left . ,own) out) (push (cons own 'out) (gethash left crossing)))
            (pcase-dolist (`(,entered . ,own) in) (push (cons own 'in) (gethash entered crossing)))))
        (dolist (table (list held within))
          (maphash (lambda (group its) (puthash group (reverse its) table)) table))
        (agent-ui-graph--make-view :items items :edges edges :held held :within within
                                   :crossing crossing :grouped t)))))

(defun agent-ui-graph--toggle (ctx id folded)
  "Return a command folding group ID in the component of CTX, or unfolding it.
FOLDED are the groups folded now."
  (lambda ()
    (let ((component (plist-get ctx :id)))
      (unless (and component (derived-mode-p 'agent-ui-canvas-mode))
        (user-error "Groups fold in a canvas"))
      (agent-ui-update component (list :folded (if (member id folded) (remove id folded)
                                                 (append folded (list id))))
                       :canvas (current-buffer)))))

(defun agent-ui-graph--fold-button (text item props ctx)
  "TEXT, a button folding ITEM (a group of PROPS' graph) or unfolding it.
TEXT itself for a node, a group holding nothing, or in CTX's still picture."
  (if (or (plist-get ctx :still) (not (memq (plist-get item :kind) '(open folded))))
      text
    (agent-ui-button text (agent-ui-graph--toggle ctx (plist-get item :id) (plist-get props :folded))
                     (if (agent-ui-graph--open-p item) "RET: fold it" "RET: unfold it"))))

;; ====== ITS LAYERS ======

(defun agent-ui-graph-layout (nodes edges)
  "The layers of NODES, by EDGES: a list of lists of node ids.
The first has the nodes nothing points to; by the longest path to each,
a cycle's edge back left out; each layer ordered by its nodes' parents'
places."
  (let* ((ids (mapcar (lambda (n) (plist-get n :id)) nodes))
         (out (make-hash-table :test #'equal))
         (state (make-hash-table :test #'equal))
         (dag nil))
    (dolist (e edges) (push (plist-get e :to) (gethash (plist-get e :from) out)))
    ;; Edges back (to a node being visited) left out: what's left has no
    ;; cycle.  Depth first, with a stack of its own (a long chain went past
    ;; `max-lisp-eval-depth'): each frame a node and its edges still to go.
    (dolist (root ids)
      (unless (gethash root state)
        (puthash root 'visiting state)
        (let ((stack (list (cons root (reverse (gethash root out))))))
          (while stack
            (let ((frame (car stack)))
              (if (null (cdr frame))
                  (progn (puthash (car frame) 'done state)
                         (pop stack))
                (let ((to (pop (cdr frame))))
                  (pcase (gethash to state)
                    ('visiting)
                    (_
                     (push (cons (car frame) to) dag)
                     (unless (gethash to state)
                       (puthash to 'visiting state)
                       (push (cons to (reverse (gethash to out))) stack)))))))))))
    (let ((layer (make-hash-table :test #'equal))
          (next (make-hash-table :test #'equal))
          (parents (make-hash-table :test #'equal))
          (waiting (make-hash-table :test #'equal))
          (ready nil))
      (dolist (id ids) (puthash id 0 layer))
      (dolist (edge dag)
        (push (cdr edge) (gethash (car edge) next))
        (push (car edge) (gethash (cdr edge) parents))
        (puthash (cdr edge) (1+ (gethash (cdr edge) waiting 0)) waiting))
      ;; Longest path: in a topological order (no cycle left), each node
      ;; placed after all its parents (it was relaxed until nothing moved,
      ;; going over every edge each time).
      (dolist (id ids) (unless (gethash id waiting) (push id ready)))
      (setq ready (nreverse ready))
      (while ready
        (let ((from (pop ready)))
          (dolist (to (gethash from next))
            (puthash to (max (gethash to layer 0) (1+ (gethash from layer))) layer)
            (when (zerop (puthash to (1- (gethash to waiting)) waiting))
              (push to ready)))))
      (let* ((depth (1+ (apply #'max 0 (hash-table-values layer))))
             (layers (let ((by (make-vector depth nil)))
                       (dolist (id ids) (push id (aref by (gethash id layer))))
                       (mapcar #'nreverse by)))
             (place (make-hash-table :test #'equal)))
        (cl-loop for l in layers
                 collect (let ((ordered
                                (if (zerop (hash-table-count place)) l
                                  ;; By the mean place of the nodes pointing to it.
                                  (mapcar #'cdr
                                          (cl-stable-sort
                                           (mapcar (lambda (id)
                                                     (let ((ps (delq nil (mapcar (lambda (p) (gethash p place))
                                                                                 (gethash id parents)))))
                                                       (cons (if ps (/ (float (apply #'+ ps)) (length ps)) 1e9) id)))
                                                   l)
                                           #'< :key #'car)))))
                           (cl-loop for id in ordered for i from 0 do (puthash id i place))
                           ordered))))))

(defun agent-ui-graph--layers (view group)
  "The layers of what GROUP holds itself in VIEW (nil: outside any group)."
  (agent-ui-graph-layout (mapcar (lambda (id) (gethash id (agent-ui-graph--view-items view)))
                                 (gethash group (agent-ui-graph--view-held view)))
                         (gethash group (agent-ui-graph--view-within view))))

;; ====== AS TEXT ======

(defun agent-ui-graph--target (edge view)
  "EDGE's target in VIEW, as text: its label, then the edge's.
In a group the edge enters, after the group's: \"ticket › build\"."
  (let* ((items (agent-ui-graph--view-items view))
         (to (gethash (plist-get edge :to) items)))
    (concat (if (agent-ui-graph--view-grouped view)
                (mapconcat (pcase-lambda (`(,group . ,_))
                             (propertize (concat (plist-get (gethash group items) :label) " › ") 'face 'agent-ui-muted))
                           (reverse (nth 4 (agent-ui-graph--way edge items))) "")
              "")
            (propertize (plist-get to :label) 'face (cadr (assq (plist-get to :status) agent-ui-graph--statuses)))
            (if (plist-get edge :label)
                (propertize (format " (%s)" (plist-get edge :label)) 'face 'agent-ui-muted)
              ""))))

(defun agent-ui-graph--item-text (item targets name-width width fold)
  "ITEM's name and arrows to TARGETS (texts), within WIDTH columns.
Its name wrapped in its column, NAME-WIDTH, its arrows and targets after its
first line, wrapped after the arrow (they were cut with …, their rest
nowhere); without targets, its name wrapped to the width.  FOLD makes each
line of its name a button, if it's a group."
  (let* ((face (cadr (assq (plist-get item :status) agent-ui-graph--statuses)))
         (face (if (memq (plist-get item :kind) '(open folded empty)) (if face (list 'bold face) 'bold) face))
         (label (agent-ui-graph--name item))
         (names (let ((room (if targets name-width width)))
                  (if (<= (string-width label) room) (list label) (agent-ui-wrap-lines label (max 1 room)))))
         (names (mapcar (lambda (n) (funcall fold (if face (propertize n 'face face) n) item)) names))
         (after (max 1 (- width name-width 4)))
         (tos (and targets
                   (let ((all (string-join targets ", ")))
                     (if (<= (string-width all) after) (list all) (agent-ui-wrap-lines all after))))))
    (if (not targets)
        (string-join names "\n")
      (string-join
       (cl-loop for i below (max (length names) (length tos))
                collect (let ((name (or (nth i names) "")) (to (nth i tos)))
                          (cond ((and to (= i 0))
                                 ;; Padded only before its arrows: no spaces at a line's end.
                                 (concat (agent-ui-pad name name-width) (propertize " ─▶ " 'face 'agent-ui-muted) to))
                                (to (concat (agent-ui-pad name name-width) "    " to))
                                (t name))))
       "\n"))))

(defun agent-ui-graph--held-text (group view out width fold)
  "What GROUP holds in VIEW (nil: all of it) as text, WIDTH columns wide.
An open group's under its label, 2 columns in.  OUT: the edges from each
item, by id; FOLD: as `agent-ui-graph--item-text' takes it."
  (let* ((items (agent-ui-graph--view-items view))
         (order (apply #'append (agent-ui-graph--layers view group)))
         (name-width (min (apply #'max (mapcar (lambda (id) (string-width (agent-ui-graph--name (gethash id items)))) order))
                          (/ width 3))))
    (mapconcat
     (lambda (id)
       (let ((item (gethash id items)))
         (concat (agent-ui-graph--item-text item (mapcar (lambda (e) (agent-ui-graph--target e view)) (gethash id out))
                                            name-width width fold)
                 (if (agent-ui-graph--open-p item)
                     (concat "\n" (replace-regexp-in-string
                                   "^" "  " (agent-ui-graph--held-text id view out (max 1 (- width 2)) fold)))
                   ""))))
     order "\n")))

(defun agent-ui-graph--text (props ctx)
  "PROPS' graph as text, for CTX."
  (if (not (or (plist-get props :nodes) (plist-get props :groups)))
      (propertize "no nodes" 'face 'agent-ui-muted)
    (let ((view (agent-ui-graph--see props))
          (out (make-hash-table :test #'equal)))
      (dolist (e (reverse (agent-ui-graph--view-edges view))) (push e (gethash (plist-get e :from) out)))
      (agent-ui-graph--held-text nil view out (plist-get ctx :width)
                                 (lambda (name item) (agent-ui-graph--fold-button name item props ctx))))))

;; ====== IN THE GUI: EACH GROUP'S FRAME ======

(defconst agent-ui-graph--min-scale 0.6
  "The smallest a graph's drawing is shrunk to fit its pane.
Smaller, its labels unreadable (an 11-node chain 11 pixels high at 24
columns), it's laid out downwards, or drawn as text.")

(defconst agent-ui-graph--head 9
  "An arrowhead's length past its line's end, in pixels.
An edge ends at its head's base, along its axis, the head drawn on to the
target (a line to the tip bent inside the head, out of its side).")

(cl-defstruct (agent-ui-graph--frame (:constructor agent-ui-graph--make-frame))
  "What a group holds itself (or the graph, outside any group), laid out.
ALONG is the way the graph goes, ACROSS the other.  LAST: its last layer;
DEPTH: each item's layer, by id; BOXES: each item's (ID ALONG ACROSS WIDTH
HEIGHT), from the frame's corner; EXTENTS: each layer's (START . END) along;
GAPS: the corridor after each; LEAD: the one before the first; LANE: the
unit the lanes beside the layers are placed by, ARC their room on each side,
TRACKS how many there are, ROUTED the last one taken; START and TOP: where
its layers' room starts, along and across (a group's title and padding
before it), BREADTH that room across; WIDTH and HEIGHT: all of it; X and Y:
its corner, once placed."
  last depth boxes extents gaps lead lane arc tracks (routed -1) start top breadth width height (x 0) (y 0))

(defun agent-ui-graph--frame (group view ctx down frames)
  "Lay out what GROUP holds in VIEW (nil: the graph), each group in it first.
For CTX, downwards if DOWN.  Its `agent-ui-graph--frame' goes into FRAMES, a
table by group, and is returned."
  (let* ((cw (plist-get ctx :char-width)) (lh (plist-get ctx :line-height))
         (items (agent-ui-graph--view-items view))
         (edges (gethash group (agent-ui-graph--view-within view)))
         (crossing (gethash group (agent-ui-graph--view-crossing view)))
         (layers (agent-ui-graph--layers view group))
         (last (1- (length layers)))
         (head agent-ui-graph--head)
         (box-h (* 2 lh))
         ;; Down, each corridor a head's length longer: its 2 lines' room
         ;; kept for the edges' turns (across, 6 columns hold both; longer,
         ;; a graph that fitted was laid out downwards).
         (gap-a (* 6 cw)) (gap-b (round (* 0.8 lh)))
         (title (and group (agent-ui-graph--name (gethash group items))))
         (sizes (make-hash-table :test #'equal))
         (depth (make-hash-table :test #'equal))
         (boxes nil) (extents nil) (gaps nil)
         ;; Each layer's widest label on an edge from it, to the next
         ;; layer or a loop.
         (room (make-vector (length layers) 0))
         (along 0) (across-max 0))
    (cl-loop for layer in layers for d from 0 do
             (dolist (id layer)
               (puthash id d depth)
               (let ((item (gethash id items)))
                 (puthash id (if (agent-ui-graph--open-p item)
                                 (let ((frame (agent-ui-graph--frame id view ctx down frames)))
                                   (cons (agent-ui-graph--frame-width frame) (agent-ui-graph--frame-height frame)))
                               (cons (* cw (+ 2 (string-width (agent-ui-graph--name item)))) box-h))
                          sizes))))
    (dolist (e edges)
      (let ((d (gethash (plist-get e :from) depth)))
        (when (and (plist-get e :label) (memq (gethash (plist-get e :to) depth) (list d (1+ d))))
          (aset room d (max (aref room d) (* 0.5 lh (string-width (plist-get e :label))))))))
    ;; Each layer a column (or a row, down); its items stacked across it.
    ;; Its extent along noted: the corridors between layers hold no box.
    (cl-loop
     for layer in layers for d from 0 do
     (let ((size (apply #'max (mapcar (lambda (id) (let ((size (gethash id sizes))) (if down (cdr size) (car size)))) layer)))
           (across 0))
       (dolist (id layer)
         (pcase-let ((`(,w . ,h) (gethash id sizes)))
           (push (list id along across w h) boxes)
           (setq across (+ across (if down w h) (if down gap-a gap-b)))))
       ;; The corridor after it as wide as its widest label from it (to
       ;; the next layer, or a loop; ~0.5 of a line a character) and 2
       ;; columns: 6 columns hid a longer label under the boxes.
       (let ((gap (if down (+ (* 2 gap-b) head) (max gap-a (+ (* 2 cw) (aref room d))))))
         (push (cons along (+ along size)) extents)
         (push gap gaps)
         (setq across-max (max across-max across)
               along (+ along size gap)))))
    (let* ((back-p (lambda (e) (agent-ui-graph--back-p e depth)))
           (routed-p (lambda (e) (or (agent-ui-graph--skip-p e depth) (funcall back-p e))))
           (routed (cl-count-if routed-p edges))
           ;; Those through its border, to or from a layer not beside it: on
           ;; a lane too, past the layers between.
           (through (cl-count-if (pcase-lambda (`(,id . ,way)) (/= (gethash id depth) (if (eq way 'in) 0 last))) crossing))
           ;; Lanes beside the stacks (above and below the rows; left and
           ;; right of the columns, down), for edges skipping a layer or
           ;; going back.
           ;; (A line more for labels on them.)
           (lane (if (> (+ routed through) 0)
                     (+ (round (* 0.9 box-h))
                        (if (seq-some (lambda (e) (and (plist-get e :label) (funcall routed-p e))) edges)
                            lh 0))
                   0))
           ;; Four lanes, shared; with groups, more edges come by: more.
           (tracks (if (agent-ui-graph--view-grouped view) (max 4 (min 12 (+ routed through))) 4))
           (arc (+ lane (round (* 0.18 lane (- tracks 4)))))
           ;; A corridor before the first layer, for edges going back to it.
           (lead (if (seq-some back-p edges) (if down (+ (* 2 gap-b) head) gap-a) 0))
           ;; A group's title above what it holds, and its padding: room for
           ;; an arrow's head between its border and its first layer.
           (title-h (if group (agent-ui-graph--title-height ctx) 0))
           (pad (if group (round (* 0.6 lh)) 0))
           (start (cond ((not group) 0) (down (+ title-h head 4)) (t (* 2 head))))
           (top (cond ((not group) 0) (down pad) (t title-h)))
           (breadth (+ (if group (- across-max (if down gap-a gap-b)) across-max) (* 2 arc)))
           ;; The corridor after a group's last layer: only for its edges
           ;; going back, or loops.
           (length (+ start lead along
                      (if (and group
                               (not (seq-some (lambda (e) (and (= (gethash (plist-get e :from) depth) last)
                                                               (<= (gethash (plist-get e :to) depth) last)))
                                              edges)))
                          (- (car gaps)) 0)
                      pad))
           (title-w (if title (* cw (+ 2 (string-width title))) 0))
           (width (ceiling (max title-w (if down (+ top breadth pad) length))))
           (height (ceiling (if down length (+ top breadth pad)))))
      (puthash group
               (agent-ui-graph--make-frame
                :last last :depth depth
                :boxes (mapcar (pcase-lambda (`(,id ,a ,c ,w ,h)) (list id (+ start lead a) (+ top arc c) w h)) boxes)
                :extents (cl-map 'vector (pcase-lambda (`(,from . ,to)) (cons (+ start lead from) (+ start lead to)))
                                 (nreverse extents))
                :gaps (vconcat (nreverse gaps))
                :lead lead :lane lane :arc arc :tracks tracks :start start :top top :breadth breadth
                :width (if group width (if down breadth (+ lead along)))
                :height (if group height (if down (+ lead along) breadth)))
               frames))))

(defun agent-ui-graph--skip-p (edge depth)
  "Whether EDGE skips a layer, DEPTH each item's."
  (> (- (gethash (plist-get edge :to) depth) (gethash (plist-get edge :from) depth)) 1))

(defun agent-ui-graph--back-p (edge depth)
  "Whether EDGE goes back (a cycle's), DEPTH each item's layer.
To its own layer or an earlier one; not a loop."
  (and (not (equal (plist-get edge :from) (plist-get edge :to)))
       (<= (gethash (plist-get edge :to) depth) (gethash (plist-get edge :from) depth))))

(defun agent-ui-graph--title-height (ctx)
  "The height of a group's title for CTX, in pixels."
  (round (* 1.4 (plist-get ctx :line-height))))

(defun agent-ui-graph--place (group x y down frames where)
  "Put GROUP's frame of FRAMES at X, Y, and what it holds in it.
Each item's box, (X Y WIDTH HEIGHT), goes into WHERE, by id.  DOWN: the
graph goes downwards."
  (let ((frame (gethash group frames)))
    (setf (agent-ui-graph--frame-x frame) x
          (agent-ui-graph--frame-y frame) y)
    (pcase-dolist (`(,id ,a ,c ,w ,h) (agent-ui-graph--frame-boxes frame))
      (let ((bx (+ x (if down c a))) (by (+ y (if down a c))))
        (puthash id (list bx by w h) where)
        (when (gethash id frames)
          (agent-ui-graph--place id bx by down frames where))))))

;; ====== IN THE GUI: ITS EDGES ======

(defun agent-ui-graph--edge-path (edge view frames where down)
  "EDGE's path in VIEW, laid out in FRAMES, the boxes in WHERE: (D X Y ANCHOR).
D is the path's, X, Y and ANCHOR its label's place.  DOWN: the graph goes
downwards.  An edge between two items a group holds itself is a curve
through the corridor between their layers; skipping a layer or going back,
it goes round, through the corridors and a lane, never a box.  One through
groups' borders goes straight to the border from the layer beside it, else
by a lane, and between the outermost two as if they were its ends."
  (pcase-let* ((`(,group ,own-from ,own-to ,out ,in) (agent-ui-graph--way edge (agent-ui-graph--view-items view)))
               (from (plist-get edge :from)) (to (plist-get edge :to))
               (head agent-ui-graph--head)
               (frame (gethash group frames)))
    (cl-labels
        ((box (id) (gethash id where))
         ;; A box's start and end along, its middle across.
         (a-start (id) (if down (nth 1 (box id)) (nth 0 (box id))))
         (a-end (id) (+ (a-start id) (if down (nth 3 (box id)) (nth 2 (box id)))))
         (c-mid (id) (if down (+ (nth 0 (box id)) (/ (nth 2 (box id)) 2.0))
                       (+ (nth 1 (box id)) (/ (nth 3 (box id)) 2.0))))
         ;; A frame's corner, along and across.
         (a0 (f) (if down (agent-ui-graph--frame-y f) (agent-ui-graph--frame-x f)))
         (c0 (f) (+ (if down (agent-ui-graph--frame-x f) (agent-ui-graph--frame-y f)) (agent-ui-graph--frame-top f)))
         (depth (f id) (gethash id (agent-ui-graph--frame-depth f)))
         (layer-end (f d) (+ (a0 f) (cdr (aref (agent-ui-graph--frame-extents f) d))))
         ;; The middle of the corridor after layer D of F (past the
         ;; last, its trailing gap's), short of the arrowheads
         ;; at its end: a routed edge's last turn before its
         ;; head, not in it.
         (after (f d)
           (+ (a0 f)
              (if (< d 0)
                  (+ (agent-ui-graph--frame-start f) (/ (- (agent-ui-graph--frame-lead f) head) 2.0))
                (let* ((extents (agent-ui-graph--frame-extents f))
                       (this (aref extents d))
                       (next (and (< (1+ d) (length extents)) (aref extents (1+ d)))))
                  (/ (+ (cdr this) (- (if next (car next) (+ (cdr this) (aref (agent-ui-graph--frame-gaps f) d))) head))
                     2.0)))))
         ;; Each routed edge its own track, a few pixels from the
         ;; others' (on one line, two read as one).
         (track (f) (mod (cl-incf (agent-ui-graph--frame-routed f)) (agent-ui-graph--frame-tracks f)))
         (turn (track) (nth (mod track 4) '(-8 8 -3 3)))
         ;; The side of F's lanes nearer to C, and one's place there.
         (first-side (f c) (< (- c (c0 f)) (/ (agent-ui-graph--frame-breadth f) 2.0)))
         (lane (f first track)
           (let ((in (* (agent-ui-graph--frame-lane f) (+ 0.2 (* 0.18 track)))))
             (+ (c0 f) (if first in (- (agent-ui-graph--frame-breadth f) in)))))
         ;; A point at ALONG, ACROSS on the screen.
         (pt (a c) (if down (format "%.1f,%.1f" c a) (format "%.1f,%.1f" a c)))
         (curve (a1 c1 a2 c2)
           (let ((bend (* 0.5 (- a2 a1))))
             (format " C%s %s %s" (pt (+ a1 bend) c1) (pt (- a2 bend) c2) (pt a2 c2))))
         (lines (points) (mapconcat (pcase-lambda (`(,a ,c)) (concat " L" (pt a c))) points ""))
         ;; A label at the middle of the way between two points.
         (midway (a1 c1 a2 c2)
           (let ((a (/ (+ a1 a2) 2)) (c (/ (+ c1 c2) 2)))
             (if down (list c (- a 4) "middle") (list a (- c 4) "middle"))))
         ;; On a lane's run from K1 to K2, beside the line (toward
         ;; the boxes on the first lane, away on the other), where no
         ;; box is.
         (beside (first lane k1 k2)
           (if down
               (list (if first (+ lane 3) (- lane 3)) (/ (+ k1 k2) 2.0) (if first "start" "end"))
             (list (/ (+ k1 k2) 2.0) (if first (+ lane 11) (- lane 3)) "middle")))
         ;; From C across in layer D1's end to C2 in layer D2's start: round
         ;; by a lane of F.  (POINTS . LABEL-AT).
         (round-by (f d1 c1 d2 c2)
           (let* ((track (track f))
                  (first (first-side f (/ (+ c1 c2) 2)))
                  (lane (lane f first track))
                  (k1 (+ (after f d1) (turn track)))
                  (k2 (+ (after f (1- d2)) (turn track))))
             (cons (list (list k1 c1) (list k1 lane) (list k2 lane) (list k2 c2))
                   (beside first lane k1 k2))))
         ;; Out through the borders of CROSSED, each (GROUP . OWN),
         ;; innermost first, from C across: (POINTS . C).
         (leave (c crossed)
           (let ((points nil))
             (pcase-dolist (`(,id . ,own) crossed)
               (let* ((f (gethash id frames)) (d (depth f own)) (end (a-end id)))
                 (unless (= d (agent-ui-graph--frame-last f))
                   (let* ((track (track f)) (k (+ (after f d) (turn track))))
                     (push (list k c) points)
                     (setq c (lane f (first-side f c) track))
                     (push (list k c) points)))
                 (push (list end c) points)))
             (cons (nreverse points) c)))
         ;; In through them, to C: the same, the points from the outside in.
         (enter (c crossed)
           (let ((points nil))
             (pcase-dolist (`(,id . ,own) crossed)
               (let* ((f (gethash id frames)) (d (depth f own)))
                 (unless (= d 0)
                   (let* ((track (track f)) (k (+ (after f (1- d)) (turn track))))
                     (push (list k c) points)
                     (setq c (lane f (first-side f c) track))
                     (push (list k c) points)))
                 (push (list (a-start id) c) points)))
             (cons points c))))
      (cond
       ((equal from to)
        ;; A loop out into the corridor after its box,
        ;; back into it (it was a line under the box).
        (let* ((c (c-mid from)) (end (a-end from))
               (size (if down (nth 2 (box from)) (nth 3 (box from))))
               ;; A group's no wider than a node's.
               (size (if (gethash from frames) (min size (nth 3 (box from)) 32) size))
               (q (* 0.25 size)) (o (* 0.35 size))
               (reach (+ end (* 1.3 (- (after frame (depth frame from)) end))))
               ;; Its head's base: from its tip (on the
               ;; box's end) toward its last control
               ;; point, the curve's way in there.
               (n (sqrt (+ (expt (- reach end) 2) (expt o 2)))))
          (cons (format "M%s C%s %s %s" (pt end (- c q)) (pt reach (- c q o)) (pt reach (+ c q o))
                        (pt (+ end (* head (/ (- reach end) n))) (+ c q (* head (/ o n)))))
                (if down
                    (list (+ c q o 3) (+ end (* 0.75 (- reach end))) "start")
                  (list (+ end (* 0.75 (- reach end)) 3) (+ c 4) "start")))))
       ((not own-from)
        ;; From a group to something in it: from its border, inside.
        (pcase-let* ((c (c-mid to)) (end (- (a-start to) head))
                     (`(,points . ,_) (enter c (append in (list (cons group own-to)))))
                     (`(,a1 ,c1) (car points)))
          (cons (concat "M" (pt a1 c1) (lines (cdr points)) (lines (list (list end c))))
                (midway a1 c1 end c))))
       ((not own-to)
        ;; To the group it's in: to its border, inside.
        (pcase-let* ((c (c-mid from)) (a1 (a-end from))
                     (`(,points . ,c2) (leave c (append out (list (cons group own-from)))))
                     (end (- (a-end group) head)))
          (cons (concat "M" (pt a1 c) (lines (butlast points)) (lines (list (list end c2))))
                (midway a1 c end c2))))
       (t
        (pcase-let* ((d1 (depth frame own-from)) (d2 (depth frame own-to))
                     (`(,before . ,c1) (leave (c-mid from) out))
                     ;; Into its target's middle, as every
                     ;; edge into it: their tips one over
                     ;; the other (beside it, they read as
                     ;; arrows to different places).
                     (`(,after . ,c2) (enter (c-mid to) in))
                     (start (concat "M" (pt (a-end from) (c-mid from)) (lines before)))
                     ;; Its last points: its target's groups' borders and
                     ;; lanes, then its head's base, along its axis.
                     (after (append after (list (list (- (a-start to) head) (c-mid to))))))
          (if (= d2 (1+ d1))
              ;; With groups, curved through the corridor only, past the end
              ;; of its layer first: a group beside it may be much longer.
              (let* ((a1 (if (agent-ui-graph--view-grouped view) (layer-end frame d1) (a-end own-from)))
                     (a2 (caar after)))
                (cons (concat start (if (= a1 (a-end own-from)) "" (lines (list (list a1 c1))))
                              (curve a1 c1 a2 c2) (lines (cdr after)))
                      (midway a1 c1 (if in a2 (a-start to)) c2)))
            (pcase-let ((`(,points . ,label-at) (round-by frame d1 c1 d2 c2)))
              (cons (concat start (lines points) (lines after)) label-at)))))))))

;; ====== IN THE GUI: ALL OF IT ======

(defun agent-ui-graph--gui (props ctx)
  "PROPS' graph as an image fitting CTX's width.
The way it goes; else downwards, if that's no taller than the pane is
wide; shrunk by `agent-ui-graph--min-scale' at most.  Else as text.  Under
it, its groups' buttons."
  ;; The check makes it a symbol (compared with "down", never true).
  (let ((down (eq (plist-get props :direction) 'down))
        (view (agent-ui-graph--see props)))
    (if-let* (((or (plist-get props :nodes) (plist-get props :groups)))
              (image (or (agent-ui-graph--svg props view ctx down)
                         (and (not down)
                              (agent-ui-graph--svg props view ctx t (* (plist-get ctx :char-width) (plist-get ctx :width)))))))
        (concat image (agent-ui-graph--fold-row props view ctx))
      (agent-ui-graph--text props ctx))))

(defun agent-ui-graph--groups-seen (view &optional group)
  "The groups seen in VIEW that fold, those in GROUP: each, then those in it."
  (cl-loop for id in (gethash group (agent-ui-graph--view-held view))
           for item = (gethash id (agent-ui-graph--view-items view))
           when (memq (plist-get item :kind) '(open folded)) collect item
           when (agent-ui-graph--open-p item) append (agent-ui-graph--groups-seen view id)))

(defun agent-ui-graph--fold-row (props view ctx)
  "A line of buttons under PROPS' image, one for each group seen in VIEW.
Each folds or unfolds its group, for the keyboard (an image is one
character); none in CTX's still picture, or without groups."
  (if-let* (((not (plist-get ctx :still)))
            (groups (agent-ui-graph--groups-seen view)))
      (concat "\n" (agent-ui-button-row
                    (mapcar (lambda (item)
                              (let ((name (agent-ui-graph--name item)))
                                (agent-ui-graph--fold-button
                                 (concat (propertize (substring name 0 2) 'face 'agent-ui-muted) (substring name 2))
                                 item props ctx)))
                            groups)
                    (plist-get ctx :width)))
    ""))

(defun agent-ui-graph--svg (props view ctx down &optional max-height)
  "PROPS' graph, seen as VIEW, as an image shrunk to CTX's width.
DOWN: laid out downwards.  Nil if it would be shrunk under
`agent-ui-graph--min-scale', or be taller than MAX-HEIGHT pixels.  A click
on a folded group's box, or on an open one's title, folds or unfolds it."
  (let* ((frames (make-hash-table :test #'equal))
         (frame (agent-ui-graph--frame nil view ctx down frames))
         (natural-w (agent-ui-graph--frame-width frame))
         (natural-h (agent-ui-graph--frame-height frame))
         (scale (min 1.0 (/ (float (* (plist-get ctx :char-width) (plist-get ctx :width))) (max 1 natural-w)))))
    (when (and (>= scale agent-ui-graph--min-scale)
               (or (null max-height) (<= (* scale natural-h) max-height)))
      (let* ((cw (plist-get ctx :char-width)) (lh (plist-get ctx :line-height))
             (svg (svg-create (round (* scale natural-w)) (round (* scale natural-h))
                              :viewBox (format "0 0 %d %d" natural-w natural-h)))
             (fg (agent-ui-chart--color 'default)) (muted (agent-ui-chart--color 'agent-ui-muted))
             (shade (lambda (part)
                      (agent-ui-progress--blend (or (face-background 'default nil t) "black") fg part)))
             (fill (funcall shade 0.07))
             (where (make-hash-table :test #'equal))
             (items (agent-ui-graph--view-items view))
             (color (lambda (item none)
                      (if-let* ((face (cadr (assq (plist-get item :status) agent-ui-graph--statuses))))
                          (agent-ui-chart--color face)
                        none)))
             (stroke (lambda (item) (if (eq (plist-get item :status) 'none) 1 2)))
             ;; The open groups, each before those in it.
             (open (cl-remove-if-not #'agent-ui-graph--open-p (agent-ui-graph--groups-seen view)))
             (group-shade (lambda (group)
                            (funcall shade (* 0.02 (length (agent-ui-graph--above (plist-get group :id) items))))))
             ;; Where a click folds or unfolds a group.
             (spots nil)
             ;; Edges' labels, drawn last, over everything (under the boxes,
             ;; a label wider than its corridor was hidden).
             (labels nil))
        ;; 10 px long, its base 1 px over its line's end (no seam
        ;; between them): HEAD past it.
        (svg--append svg (dom-node 'defs nil
                                   (dom-node 'marker `((id . "arrow") (viewBox . "0 0 10 10")
                                                       (refX . ,(number-to-string (- 10 agent-ui-graph--head))) (refY . "5")
                                                       (markerUnits . "userSpaceOnUse")
                                                       (markerWidth . "10") (markerHeight . "10") (orient . "auto"))
                                             (dom-node 'path `((d . "M0,0 L10,5 L0,10 z") (fill . ,muted))))))
        (agent-ui-graph--place nil 0 0 down frames where)
        (dolist (group open)
          (pcase-let ((`(,x ,y ,w ,h) (gethash (plist-get group :id) where)))
            (svg-rectangle svg x y w h :rx 8 :fill (funcall group-shade group)
                           :stroke (funcall color group muted) :stroke-width (funcall stroke group))))
        (dolist (e (agent-ui-graph--view-edges view))
          (pcase-let ((`(,d . ,label-at) (agent-ui-graph--edge-path e view frames where down)))
            (svg--append svg (dom-node 'path `((d . ,d) (fill . "none") (stroke . ,muted) (stroke-width . "1.5")
                                               (stroke-linejoin . "round") (marker-end . "url(#arrow)"))))
            (when (plist-get e :label)
              (push (append label-at (list (plist-get e :label))) labels))))
        (cl-flet ((spot (item x y w h)
                    (push (list (* scale x) (* scale y) (* scale w) (* scale h)
                                (agent-ui-graph--toggle ctx (plist-get item :id) (plist-get props :folded)))
                          spots)))
          (dolist (node (if (agent-ui-graph--view-grouped view) (hash-table-values items) (plist-get props :nodes)))
            (unless (agent-ui-graph--open-p node)
              (pcase-let ((`(,x ,y ,w ,h) (gethash (plist-get node :id) where)))
                (svg-rectangle svg x y w h :rx 6 :fill fill
                               :stroke (funcall color node muted) :stroke-width (funcall stroke node))
                (when (eq (plist-get node :kind) 'folded) (spot node x y w h))
                (agent-ui-chart--svg-text svg ctx (agent-ui-graph--name node) (+ x (/ w 2.0)) (+ y (* 0.62 h))
                                          :fill (funcall color node fg) :text-anchor "middle"))))
          (dolist (group open)
            (pcase-let ((`(,x ,y ,w ,_) (gethash (plist-get group :id) where))
                        (name (agent-ui-graph--name group))
                        (title-h (agent-ui-graph--title-height ctx)))
              ;; Down, edges into it come through its title's line: they pass
              ;; under it.
              (when down
                (svg-rectangle svg (+ x (* 0.5 cw)) (+ y 3) (+ cw (* 0.5 lh (string-width name))) (- title-h 6)
                               :fill (funcall group-shade group)))
              (spot group x y w title-h)
              (agent-ui-chart--svg-text svg ctx name (+ x cw) (+ y lh)
                                        :fill (funcall color group fg) :text-anchor "start"))))
        (pcase-dolist (`(,x ,y ,anchor ,text) (nreverse labels))
          (agent-ui-chart--svg-text svg ctx text x y :fill muted :text-anchor anchor))
        (let ((image (agent-ui-chart--image svg)))
          (if (and spots (not (plist-get ctx :still)))
              (agent-ui--spots image spots "Click a group's title, or its box: fold or unfold it")
            image))))))

(agent-ui-define graph
  "A graph: nodes and the edges between them, laid out by itself.
NODES (names, or {\"id\", \"label\", \"status\"}) and EDGES ([from, to], or
{\"from\", \"to\", \"label\"}); a node only an edge names is one too.  Laid
out in layers: boxes and arrows in the GUI (left to right, or DIRECTION
\"down\"), each node's arrows as text.  STATUS ok, error, warning, active
colours a node.  GROUPS hold nodes, and other groups: a titled border round
them; an edge may go to a group, or to a node in one.  The user folds one to
a box with its COUNT (RET, a click).  For module dependencies, a state
machine, a call graph, a flow with sub-flows."
  :props ((nodes list "The nodes: names, or {\"id\", \"label\", \"status\"}")
          (edges list "The edges: [from, to], or {\"from\", \"to\", \"label\"}; a group's id is an end too")
          (groups list "The groups: {\"id\", \"label\", \"status\", \"count\", \"nodes\", \"groups\"}, nodes as in nodes, groups up to 4 deep; count is said when it's folded")
          (folded list "The groups folded, their ids: how they start, then the user's (leave it out of an update)")
          (direction (choice right down) "The way it goes: right (default) or down" :default right))
  :example (:title "Modules"
            :nodes ("lexer" "parser" (:id "checker" :status "error") "codegen")
            :edges (("lexer" "parser") ("parser" "checker") ("parser" "codegen") ("checker" "codegen")))
  :check #'agent-ui-graph--check
  :text #'agent-ui-graph--text
  :gui #'agent-ui-graph--gui)


(provide 'agent-ui-graph)

;;; agent-ui-graph.el ends here
