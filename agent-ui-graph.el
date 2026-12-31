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
;; {"from", "to", "label", "back", "line"}); a node only an edge names is one
;; too.  Laid out by itself (no Graphviz): in layers by the longest path to each
;; node (a cycle's edge back ignored for that: those that say BACK, then the
;; ones found from the first node on), each layer's nodes ordered by their
;; parents' places.  In the GUI, an SVG: boxes, curved arrows, left to right
;; (or down); shrunk to the pane's width.  An edge's label is beside its own
;; line, in room kept for it (`agent-ui-graph--corridor',
;; `agent-ui-graph--lane'), or on it if it has none to itself.  As text, each
;; node's arrows, layer by layer.  STATUS ok, error, warning, active colours a
;; node.  With VIEWPORT, the SVG is never shrunk to text: it's seen through
;; an image that many lines high, to move and zoom (agent-ui-viewport.el).
;; An edge whose LINE is dashed is of another kind: a dashed line with a
;; hollow head, as text "╌▷" on a line of its own.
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
(require 'agent-ui-viewport)

(declare-function agent-ui-update "agent-ui-canvas")

(defconst agent-ui-graph--statuses
  '((none nil) (ok agent-ui-success) (error agent-ui-error) (warning agent-ui-warning) (active agent-ui-accent))
  "Each status: its face.")

(defconst agent-ui-graph--lines '((solid . "─▶") (dashed . "╌▷"))
  "Each line an edge may be: its arrow as text.")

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
  "Return EDGES, one listed twice once, whether it says :back or not.
A solid one and a dashed one are two."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-loop for e in edges
             for key = (list (plist-get e :from) (plist-get e :to) (plist-get e :label) (plist-get e :line))
             unless (gethash key seen) collect (puthash key e seen))))

(defun agent-ui-graph--looks (edge)
  "What checked EDGE says besides its ends and label, to put in another.
\(:back t) if it goes back, (:line dashed) if it's dashed: both, or nil."
  (append (and (plist-get edge :back) (list :back t))
          (and (plist-get edge :line) (list :line (plist-get edge :line)))))

(defun agent-ui-graph--checked-looks (edge i)
  "What EDGE, the Ith given, says of `agent-ui-graph--looks', checked."
  (let* ((back (plist-get edge :back))
         (given (plist-get edge :line))
         (line (if (stringp given) (intern-soft given) (or given 'solid))))
    (unless (memq back '(nil t :false))
      (agent-ui--fail "graph: edge %d's back is true or false, not %s" i (agent-ui--show-value back)))
    (unless (and line (assq line agent-ui-graph--lines))
      (agent-ui--fail "graph: edge %d's line is solid or dashed, not %s" i (agent-ui--show-value given)))
    (append (and (eq back t) (list :back t)) (and (eq line 'dashed) (list :line line)))))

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
                                 (append (list :from (plist-get e :from) :to (plist-get e :to) :label (plist-get e :label))
                                         (agent-ui-graph--checked-looks e i)))
                                (t (agent-ui--fail "graph: edge %d must be [from, to], or {\"from\", \"to\", \"label\"}" i)))))
       (edges (agent-ui-graph--once edges)))
    (agent-ui-graph--check-nesting groups group-cells)
    (dolist (group groups)
      (when (gethash (plist-get group :id) cells)
        (agent-ui--fail "graph: %s is both a node and a group" (plist-get group :id))))
    (unless (cl-every #'stringp (plist-get props :folded))
      (agent-ui--fail "graph: folded must be a list of groups' ids"))
    (when-let* ((lines (plist-get props :viewport))
                ((not (<= 5 lines 500))))
      (agent-ui--fail "graph: viewport is its height in lines, 5 to 500, not %d" lines))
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
leaves or enters; BORDERING, the edges between it and something in it, each
\(EDGE . out) or (EDGE . in).  One of WITHIN has the edge of EDGES it's a
part of, :edge, if it isn't one itself.  GROUPED: whether there are groups."
  items edges held within crossing bordering grouped)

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
                                     :crossing (make-hash-table :test #'equal)
                                     :bordering (make-hash-table :test #'equal)))
      (let ((items (make-hash-table :test #'equal))
            (crossing (make-hash-table :test #'equal))
            (bordering (make-hash-table :test #'equal))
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
                                collect (append (list :from from :to to :label (plist-get e :label))
                                                (agent-ui-graph--looks e))))))
        (dolist (e edges)
          (pcase-let ((`(,group ,from ,to ,out ,in) (agent-ui-graph--way e items)))
            (cond ((not from) (push (cons to 'in) (gethash group crossing))
                   (push (cons e 'in) (gethash group bordering)))
                  ((not to) (push (cons from 'out) (gethash group crossing))
                   (push (cons e 'out) (gethash group bordering)))
                  (t (push (append (list :from from :to to :label (plist-get e :label) :edge e) (agent-ui-graph--looks e))
                           (gethash group within))))
            (pcase-dolist (`(,left . ,own) out) (push (cons own 'out) (gethash left crossing)))
            (pcase-dolist (`(,entered . ,own) in) (push (cons own 'in) (gethash entered crossing)))))
        (dolist (table (list held within bordering))
          (maphash (lambda (group its) (puthash group (reverse its) table)) table))
        (agent-ui-graph--make-view :items items :edges edges :held held :within within
                                   :crossing crossing :bordering bordering :grouped t)))))

(defun agent-ui-graph--toggle (ctx id folded)
  "Return a command folding group ID in the component of CTX, or unfolding it.
FOLDED are the groups folded now.  Drawn by other code than a canvas: what
its own function (CTX's :viewport, its :fold) returns of ID, nil for one
that doesn't fold."
  (if-let* ((fold (plist-get (plist-get ctx :viewport) :fold)))
      (funcall fold id)
    (lambda ()
      (let ((component (plist-get ctx :id)))
        (unless (and component (derived-mode-p 'agent-ui-canvas-mode))
          (user-error "Groups fold in a canvas"))
        (agent-ui-update component (list :folded (if (member id folded) (remove id folded)
                                                   (append folded (list id))))
                         :canvas (current-buffer))))))

(defun agent-ui-graph--node-spot (ctx id)
  "What a click on node ID does and says, drawn for CTX: (ACTION HELP), or nil.
As the code drawing it has it: its CTX's :viewport, its :click and :help.
Nil without them, in a canvas say: a node is no button."
  (when-let* ((own (plist-get ctx :viewport))
              (click (plist-get own :click))
              (action (funcall click id)))
    (list action (or (and (plist-get own :help) (funcall (plist-get own :help) id)) "Click it"))))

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
a cycle's edge back left out: each that says so (:back), then, of a cycle
still there, the one found from its first node on.  Each layer ordered by
its nodes' parents' places."
  (let* ((ids (mapcar (lambda (n) (plist-get n :id)) nodes))
         (out (make-hash-table :test #'equal))
         (state (make-hash-table :test #'equal))
         (dag nil))
    (dolist (e edges)
      (unless (eq (plist-get e :back) t)
        (push (plist-get e :to) (gethash (plist-get e :from) out))))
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
  "ITEM's name and arrows to TARGETS, within WIDTH columns.
TARGETS: (LINE . TEXT) each, LINE its edge's (nil: solid).  Those of the
dashed edges after the others, on a line of their own.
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
         ;; Each line after the name's column: its arrow's, or under one.
         (tos (cl-loop for (line . arrow) in agent-ui-graph--lines
                       for its = (seq-filter (lambda (to) (eq (or (car to) 'solid) line)) targets)
                       for all = (mapconcat #'cdr its ", ")
                       when its
                       append (cl-loop for text in (if (<= (string-width all) after) (list all)
                                                     (agent-ui-wrap-lines all after))
                                       for first = t then nil
                                       collect (concat (if first (propertize (concat " " arrow " ") 'face 'agent-ui-muted)
                                                         "    ")
                                                       text)))))
    (if (not targets)
        (string-join names "\n")
      (string-join
       (cl-loop for i below (max (length names) (length tos))
                collect (let ((name (or (nth i names) "")) (to (nth i tos)))
                          ;; Padded only before its arrows: no spaces at a line's end.
                          (if to (concat (agent-ui-pad name name-width) to) name)))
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
         (concat (agent-ui-graph--item-text item (mapcar (lambda (e) (cons (plist-get e :line) (agent-ui-graph--target e view)))
                                                         (gethash id out))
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

(cl-defstruct (agent-ui-graph--corridor (:constructor agent-ui-graph--make-corridor))
  "The room between two layers, along, cut in zones one after the other.
Each has one thing in it, so that no line crosses a label: OUT, the turns of
the edges leaving for a lane, and loops; SOURCE, the labels beside their
edge's start; MIDDLE, the curves, and the labels on them; TARGET, the labels
beside their edge's end; IN, the turns of the edges coming from a lane; then
the arrowheads.  While it's laid out each is what the zone needs (OUT and IN
how many turns, the others pixels); then where it starts, HEADS where IN
ends.  LOOPS: whether there are any.  LEFT and ENTERED: the turns taken."
  (out 0) (source 0) (middle 0) (target 0) (in 0) heads loops slots (left -1) (entered -1))

(cl-defstruct (agent-ui-graph--lane (:constructor agent-ui-graph--make-lane))
  "A line's room beside the layers, for the edges going round them.
FIRST: whether it's before them, across.  WIDTH: its labels' room; TAKEN:
the stretches along it that are, each (FROM . TO); AT: its place across."
  first (width 0) taken at)

(cl-defstruct (agent-ui-graph--mark (:constructor agent-ui-graph--make-mark))
  "Where an edge's label goes, and the lane it takes.
TEXT: the label (nil: none).  KIND: source or target, beside that end of the
edge; middle, on it; loop; lane, beside its run on LANE.  AT: a middle one's
place in its zone, a lane's place along."
  text kind at lane)

(cl-defstruct (agent-ui-graph--frame (:constructor agent-ui-graph--make-frame))
  "What a group holds itself (or the graph, outside any group), laid out.
ALONG is the way the graph goes, ACROSS the other.  LAST: its last layer;
DEPTH: each item's layer, by id; BOXES: each item's (ID ALONG ACROSS WIDTH
HEIGHT), from the frame's corner; CORRIDORS: the one before the first layer,
then the one after each; MARKS: each edge's `agent-ui-graph--mark', by the
edge; STACK: where its layers start and end across, (START . END), the lanes
on both sides; THROUGH: the last lane taken by an edge through its border;
WIDTH and HEIGHT: all of it; X and Y: its corner, once placed."
  last depth boxes corridors marks stack (through -1) width height (x 0) (y 0))

(defconst agent-ui-graph--turns 5
  "How many turns side by side in a corridor; more take the same places.")

(defconst agent-ui-graph--through 6
  "How many lanes, on a side, for the edges through a group's border.")

(defconst agent-ui-graph--lanes 8
  "How many lanes, on a side, for the edges going round the layers.")

(defun agent-ui-graph--label-width (text ctx)
  "The width of TEXT, an edge's label, in pixels, for CTX.
About half a line a character."
  (* 0.5 (plist-get ctx :line-height) (string-width text)))

(defun agent-ui-graph--label-length (text ctx down)
  "The room along for TEXT, an edge's label, for CTX, downwards if DOWN."
  (if down (+ (plist-get ctx :line-height) 4) (+ (agent-ui-graph--label-width text ctx) 12)))

(defun agent-ui-graph--mark-edges (group view depth last ctx down)
  "What the edges of GROUP in VIEW need: (CORRIDORS . MARKS).
DEPTH: each item's layer, LAST the last one, for CTX, downwards if DOWN.  As
`agent-ui-graph--frame' has them, but the corridors' zones not placed.
A label is beside the end of its edge no other edge between the same layers
shares; if both are shared, on the edge's middle, a place along of its own.
Edges with the same ends are one line: their labels are one."
  (let ((corridors (cl-map 'vector (lambda (_) (agent-ui-graph--make-corridor)) (make-vector (+ last 2) nil)))
        (marks (make-hash-table :test #'eq))
        (leaving (make-hash-table :test #'equal))
        (entering (make-hash-table :test #'equal))
        (lines (make-hash-table :test #'equal))
        (loops (make-hash-table :test #'equal))
        (order nil))
    (cl-flet* ((corridor (d) (aref corridors (1+ d)))
               (needs (text) (agent-ui-graph--label-length text ctx down))
               (in-middle (edge text corridor)
                 (puthash edge (agent-ui-graph--make-mark :text text :kind 'middle
                                                          :at (+ (agent-ui-graph--corridor-middle corridor) (/ (needs text) 2.0)))
                          marks)
                 (cl-incf (agent-ui-graph--corridor-middle corridor) (needs text))))
      (dolist (e (gethash group (agent-ui-graph--view-within view)))
        (let* ((edge (or (plist-get e :edge) e)) (text (plist-get e :label))
               (from (plist-get e :from)) (to (plist-get e :to))
               (d1 (gethash from depth)) (d2 (gethash to depth))
               (after (corridor d1)))
          (cond
           ((equal from to)
            (setf (agent-ui-graph--corridor-loops after) t)
            (when text
              (if-let* ((mark (gethash from loops)))
                  (cl-callf concat (agent-ui-graph--mark-text mark) ", " text)
                (puthash edge (puthash from (agent-ui-graph--make-mark :text text :kind 'loop) loops) marks))
              (cl-callf max (agent-ui-graph--corridor-source after)
                (needs (agent-ui-graph--mark-text (gethash from loops))))))
           ((= d2 (1+ d1))
            (let* ((ends (list from to (plist-get edge :from) (plist-get edge :to)))
                   (line (gethash ends lines)))
              (unless line
                (cl-incf (gethash from leaving 0))
                (cl-incf (gethash to entering 0))
                (push (setq line (list edge from to d1)) order)
                (puthash ends line lines))
              (when text (nconc line (list text)))))
           (t (cl-incf (agent-ui-graph--corridor-out after))
              (cl-incf (agent-ui-graph--corridor-in (corridor (1- d2))))
              (puthash edge (agent-ui-graph--make-mark :text text :kind 'lane) marks)))))
      (pcase-dolist (`(,edge ,from ,to ,d . ,texts) (nreverse order))
        (when texts
          (let ((text (string-join texts ", ")) (corridor (corridor d)))
            (cond ((= 1 (gethash to entering))
                   (puthash edge (agent-ui-graph--make-mark :text text :kind 'target) marks)
                   (cl-callf max (agent-ui-graph--corridor-target corridor) (needs text)))
                  ((= 1 (gethash from leaving))
                   (puthash edge (agent-ui-graph--make-mark :text text :kind 'source) marks)
                   (cl-callf max (agent-ui-graph--corridor-source corridor) (needs text)))
                  (t (in-middle edge text corridor))))))
      ;; Those through its border, to or from a layer not beside it: by a lane.
      (pcase-dolist (`(,id . ,way) (gethash group (agent-ui-graph--view-crossing view)))
        (let ((d (gethash id depth)))
          (cond ((and (eq way 'in) (/= d 0)) (cl-incf (agent-ui-graph--corridor-in (corridor (1- d)))))
                ((and (eq way 'out) (/= d last)) (cl-incf (agent-ui-graph--corridor-out (corridor d)))))))
      (pcase-dolist (`(,edge . ,way) (gethash group (agent-ui-graph--view-bordering view)))
        (when (plist-get edge :label)
          (in-middle edge (plist-get edge :label) (corridor (if (eq way 'in) -1 last))))))
    (cons corridors marks)))

(defun agent-ui-graph--place-corridor (corridor at least bend)
  "Put CORRIDOR's zones at AT, along, and return where it ends.
LEAST: the shortest it is; BEND: the room its curves need at least."
  (pcase-let (((cl-struct agent-ui-graph--corridor out source middle target in loops) corridor))
    (let* ((out (max (if (> out 0) (+ 4 (* 5 (min out agent-ui-graph--turns))) 0) (if loops 20 0)))
           (in (if (> in 0) (+ 4 (* 5 (min in agent-ui-graph--turns))) 0))
           (curves (+ middle (max bend (- least out source middle target in agent-ui-graph--head)))))
      (setf (agent-ui-graph--corridor-out corridor) at
            (agent-ui-graph--corridor-source corridor) (cl-incf at out)
            (agent-ui-graph--corridor-middle corridor) (cl-incf at source)
            ;; The labels on the curves, in the middle of them.
            (agent-ui-graph--corridor-slots corridor) (+ at (/ (- curves middle) 2.0))
            (agent-ui-graph--corridor-target corridor) (cl-incf at curves)
            (agent-ui-graph--corridor-in corridor) (cl-incf at target)
            (agent-ui-graph--corridor-heads corridor) (cl-incf at in))
      (+ at agent-ui-graph--head))))

(defun agent-ui-graph--place-lanes (routed corridors marks breadth inner ctx down)
  "Give each of ROUTED, edges going round the layers, a lane.
Each is (EDGE D1 C1 D2 C2): its ends' layers, and their places across.
Written in MARKS, their labels' places with them; two on a lane only if
they're apart along it, labels and all, the shorter nearer to the layers.
CORRIDORS are placed, the layers BREADTH across; INNER: the room beside them
taken by others.  For CTX, downwards if DOWN.  Return (BEFORE AFTER END):
the room the lanes take on each side, and where their labels end along."
  (let ((sides (list nil nil)) (used (list 0 0)) (end 0) (busy nil) (n 0)
        (lh (plist-get ctx :line-height)))
    (cl-flet ((corridor (d) (aref corridors (1+ d)))
              (apart (from to stretches)
                (cl-loop for (a . b) in stretches never (and (< from b) (> to a)))))
      (setq routed
            (cl-loop for (edge d1 c1 d2 c2) in routed
                     for out = (corridor d1) for in = (corridor (1- d2))
                     for k1 = (agent-ui-graph--corridor-out out)
                     for k2 = (agent-ui-graph--corridor-heads in)
                     ;; Where they cross the lanes nearer to the layers.
                     do (cl-pushnew (cons k1 (agent-ui-graph--corridor-source out)) busy :test #'equal)
                     (cl-pushnew (cons (agent-ui-graph--corridor-in in) k2) busy :test #'equal)
                     collect (list edge (min k1 k2) (max k1 k2) (/ (+ c1 c2) 2.0))))
      (pcase-dolist (`(,edge ,from ,to ,mid) (cl-stable-sort routed #'< :key (lambda (r) (- (nth 2 r) (nth 1 r)))))
        (let* ((mark (gethash edge marks))
               (text (agent-ui-graph--mark-text mark))
               (half (if text (/ (agent-ui-graph--label-length text ctx down) 2.0) 0))
               (near (if (< mid (/ breadth 2.0)) 0 1))
               ;; The other side once this one is much the wider.
               (side (if (> (nth near used) (+ (nth (- 1 near) used) 40)) (- 1 near) near)))
          (when text
            (let ((places (mapcar (lambda (part) (max half (+ from (* part (- to from))))) '(0.5 0.35 0.65 0.2 0.8))))
              (setf (agent-ui-graph--mark-at mark)
                    (or (seq-find (lambda (at) (apart (- at half) (+ at half) busy)) places) (car places)))
              (setq from (min from (- (agent-ui-graph--mark-at mark) half))
                    to (max to (+ (agent-ui-graph--mark-at mark) half))
                    end (max end to))))
          (let* ((lanes (nth side sides))
                 ;; Looked for among a few hundred at most.
                 (lane (and (< (cl-incf n) 300)
                            (seq-find (lambda (l) (apart from to (agent-ui-graph--lane-taken l))) lanes))))
            (unless lane
              (if (< (length lanes) agent-ui-graph--lanes)
                  (setf lane (agent-ui-graph--make-lane :first (= side 0))
                        (nth side sides) (append lanes (list lane))
                        (nth side used) (+ (nth side used) 8))
                (setq lane (nth (mod n agent-ui-graph--lanes) lanes))))
            (push (cons from to) (agent-ui-graph--lane-taken lane))
            (setf (agent-ui-graph--mark-lane mark) lane)
            (when text
              (let ((width (if down (+ 10 (agent-ui-graph--label-width text ctx)) (+ lh 4))))
                (cl-incf (nth side used) (max 0 (- width (agent-ui-graph--lane-width lane))))
                (cl-callf max (agent-ui-graph--lane-width lane) width)))))))
    ;; Each lane's labels on its far side: the next lane past them.
    (append (cl-loop for lanes in sides
                     collect (let ((at inner))
                               (dolist (lane lanes)
                                 (cl-incf at 8)
                                 (setf (agent-ui-graph--lane-at lane)
                                       (if (agent-ui-graph--lane-first lane) (- at) (+ breadth at)))
                                 (cl-incf at (agent-ui-graph--lane-width lane)))
                               (if (> at 0) (+ at 4) 0)))
            (list end))))

(defun agent-ui-graph--reach (edges bordering marks ctx down)
  "How far from its middle, across, each item's edges' labels go.
Of EDGES, and of BORDERING, those between its group and one, each (EDGE .
ID); MARKS theirs; for CTX, downwards if DOWN.  A table of (BEFORE . AFTER)
by id; the labels of its loops are on the other side of its line than
its arrows'."
  (let ((reach (make-hash-table :test #'equal)))
    (cl-labels ((reaches (id before after)
                  (let ((old (gethash id reach '(0 . 0))))
                    (puthash id (cons (max before (car old)) (max after (cdr old))) reach)))
                (width (text) (if down (agent-ui-graph--label-width text ctx) (plist-get ctx :line-height)))
                (on (id text) (let ((half (+ 2 (/ (width text) 2.0)))) (reaches id half half))))
      (dolist (e edges)
        (when-let* ((mark (gethash (or (plist-get e :edge) e) marks))
                    (text (agent-ui-graph--mark-text mark)))
          (pcase (agent-ui-graph--mark-kind mark)
            ('loop (let ((past (+ 14 (width text)))) (reaches (plist-get e :from) (if down past 0) (if down 0 past))))
            ('middle (on (plist-get e :from) text)
                     (on (plist-get e :to) text))
            ((and (or 'source 'target) kind)
             (let ((past (+ 8 (width text))))
               (reaches (plist-get e (if (eq kind 'source) :from :to)) (if down 0 past) (if down past 0)))))))
      (pcase-dolist (`(,edge . ,id) bordering)
        (when (plist-get edge :label) (on id (plist-get edge :label)))))
    reach))

(defun agent-ui-graph--frame (group view ctx down frames)
  "Lay out what GROUP holds in VIEW (nil: the graph), each group in it first.
For CTX, downwards if DOWN.  Its `agent-ui-graph--frame' goes into FRAMES, a
table by group, and is returned."
  (let* ((cw (plist-get ctx :char-width)) (lh (plist-get ctx :line-height))
         (items (agent-ui-graph--view-items view))
         (edges (gethash group (agent-ui-graph--view-within view)))
         (layers (agent-ui-graph--layers view group))
         (last (1- (length layers)))
         (head agent-ui-graph--head)
         ;; Between two boxes across, and two layers (across, 6 columns;
         ;; longer, a graph that fitted was laid out downwards).
         (gap (if down (* 6 cw) (round (* 0.8 lh))))
         (least (if down (+ (* 2 (round (* 0.8 lh))) head) (* 6 cw)))
         (title (and group (agent-ui-graph--name (gethash group items))))
         (sizes (make-hash-table :test #'equal))
         (depth (make-hash-table :test #'equal))
         (middles (make-hash-table :test #'equal))
         (boxes nil) (stack 0))
    (cl-loop for layer in layers for d from 0 do
             (dolist (id layer)
               (puthash id d depth)
               (let ((item (gethash id items)))
                 (puthash id (if (agent-ui-graph--open-p item)
                                 (let ((frame (agent-ui-graph--frame id view ctx down frames)))
                                   (cons (agent-ui-graph--frame-width frame) (agent-ui-graph--frame-height frame)))
                               (cons (* cw (+ 2 (string-width (agent-ui-graph--name item)))) (* 2 lh)))
                          sizes))))
    (pcase-let* ((`(,corridors . ,marks) (agent-ui-graph--mark-edges group view depth last ctx down))
                 (reach (agent-ui-graph--reach
                         edges
                         (cl-loop for (e . _) in (gethash group (agent-ui-graph--view-bordering view))
                                  for (_ from to . _) = (agent-ui-graph--way e items)
                                  collect (cons e (or from to)))
                         marks ctx down))
                 ;; A group's title above what it holds, and its padding: room for
                 ;; an arrow's head between its border and its first layer.
                 (title-h (if group (agent-ui-graph--title-height ctx) 0))
                 (pad (if group (round (* 0.6 lh)) 0))
                 (start (cond ((not group) 0) (down (+ title-h head 4)) (t (* 2 head))))
                 (top (cond ((not group) 0) (down pad) (t title-h)))
                 (used-p (lambda (c) (or (agent-ui-graph--corridor-loops c)
                                         (> (+ (agent-ui-graph--corridor-out c) (agent-ui-graph--corridor-middle c)
                                               (agent-ui-graph--corridor-in c))
                                            0))))
                 (along (if (funcall used-p (aref corridors 0))
                            (agent-ui-graph--place-corridor (aref corridors 0) start 0 4)
                          start)))
      ;; Each layer a column (or a row, down); its items stacked across it,
      ;; apart enough for their edges' labels.
      (cl-loop
       for layer in layers for d from 0 do
       (let ((size 0) (across 0) (clear nil))
         (dolist (id layer)
           (pcase-let* ((`(,w . ,h) (gethash id sizes))
                        (breadth (if down w h))
                        (`(,before . ,after) (gethash id reach '(0 . 0)))
                        ;; Past the labels of the one before it.
                        (mid (max (+ across (/ breadth 2.0)) (if clear (+ clear before 6) (if down before 0)))))
             (push (list id along (- mid (/ breadth 2.0)) w h) boxes)
             (puthash id mid middles)
             (setq size (max size (if down h w))
                   across (+ mid (/ breadth 2.0) gap)
                   clear (+ mid after)
                   stack (max stack (- across gap) clear))))
         (cl-incf along size)
         (let ((corridor (aref corridors (1+ d))))
           ;; The corridor after a group's last layer: only if it's used.
           (when (or (not group) (< d last) (funcall used-p corridor))
             (setq along (agent-ui-graph--place-corridor corridor along (if (and group (= d last)) 0 least)
                                                         (if (< d last) 18 0)))))))
      (pcase-let* ((through (cl-count-if (pcase-lambda (`(,id . ,way)) (/= (gethash id depth) (if (eq way 'in) 0 last)))
                                         (gethash group (agent-ui-graph--view-crossing view))))
                   (`(,before ,after ,end)
                    (agent-ui-graph--place-lanes
                     (cl-loop for e in edges for from = (plist-get e :from) for to = (plist-get e :to)
                              for mark = (gethash (or (plist-get e :edge) e) marks)
                              when (and mark (eq (agent-ui-graph--mark-kind mark) 'lane))
                              collect (list (or (plist-get e :edge) e) (gethash from depth) (gethash from middles)
                                            (gethash to depth) (gethash to middles)))
                     corridors marks stack (if (> through 0) (+ 2 (* 6 (min through agent-ui-graph--through))) 0) ctx down))
                   (length (+ (max along end) pad))
                   (breadth (+ top before stack after pad))
                   (title-w (if title (* cw (+ 2 (string-width title))) 0)))
        (puthash group
                 (agent-ui-graph--make-frame
                  :last last :depth depth :corridors corridors :marks marks
                  :boxes (mapcar (pcase-lambda (`(,id ,a ,c ,w ,h)) (list id a (+ top before c) w h)) boxes)
                  :stack (cons (+ top before) (+ top before stack))
                  :width (ceiling (max title-w (if down breadth length)))
                  :height (ceiling (if down length breadth)))
                 frames)))))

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

(defun agent-ui-graph--edge-path (edge view frames where ctx down)
  "EDGE's path in VIEW, laid out in FRAMES, the boxes in WHERE: (D . LABEL).
D is the path's, LABEL its label's (X Y ANCHOR TEXT), or nil; for CTX.  DOWN:
the graph goes downwards.  An edge between two items a group holds itself is
a curve through the corridor between their layers; skipping a layer or going
back, it goes round, through the corridors and a lane, never a box.  One
through groups' borders goes straight to the border from the layer beside
it, else by a lane, and between the outermost two as if they were its ends."
  (pcase-let* ((`(,group ,own-from ,own-to ,out ,in) (agent-ui-graph--way edge (agent-ui-graph--view-items view)))
               (from (plist-get edge :from)) (to (plist-get edge :to))
               (head agent-ui-graph--head)
               (lh (plist-get ctx :line-height))
               (frame (gethash group frames))
               (mark (gethash edge (agent-ui-graph--frame-marks frame)))
               (text (and mark (agent-ui-graph--mark-text mark))))
    (cl-labels
        ((box (id) (gethash id where))
         ;; A box's start and end along, its middle across.
         (a-start (id) (if down (nth 1 (box id)) (nth 0 (box id))))
         (a-end (id) (+ (a-start id) (if down (nth 3 (box id)) (nth 2 (box id)))))
         (c-mid (id) (if down (+ (nth 0 (box id)) (/ (nth 2 (box id)) 2.0))
                       (+ (nth 1 (box id)) (/ (nth 3 (box id)) 2.0))))
         ;; A frame's corner, along and across.
         (a0 (f) (if down (agent-ui-graph--frame-y f) (agent-ui-graph--frame-x f)))
         (c0 (f) (if down (agent-ui-graph--frame-x f) (agent-ui-graph--frame-y f)))
         (depth (f id) (gethash id (agent-ui-graph--frame-depth f)))
         (corridor (f d) (aref (agent-ui-graph--frame-corridors f) (1+ d)))
         ;; Where a zone (its accessor) of the corridor after layer D of F starts.
         (zone (f d which) (+ (a0 f) (funcall which (corridor f d))))
         ;; Each edge going round turns a few pixels from the others (on
         ;; one line, two read as one).
         (turn (n) (* 5 (mod n agent-ui-graph--turns)))
         (turn-out (f d)
           (+ (zone f d #'agent-ui-graph--corridor-out) 5
              (turn (cl-incf (agent-ui-graph--corridor-left (corridor f d))))))
         (turn-in (f d)
           (+ (zone f (1- d) #'agent-ui-graph--corridor-in) 2
              (turn (cl-incf (agent-ui-graph--corridor-entered (corridor f (1- d)))))))
         ;; A lane of F for an edge through its border, on the side nearer to C.
         (through (f c)
           (let ((past (* 6 (1+ (mod (cl-incf (agent-ui-graph--frame-through f)) agent-ui-graph--through)))))
             (pcase-let ((`(,start . ,end) (agent-ui-graph--frame-stack f)))
               (+ (c0 f) (if (< (- c (c0 f)) (/ (+ start end) 2.0)) (- start past) (+ end past))))))
         ;; A point at ALONG, ACROSS on the screen.
         (pt (a c) (if down (format "%.1f,%.1f" c a) (format "%.1f,%.1f" a c)))
         (curve (a1 c1 a2 c2)
           (let ((bend (* 0.5 (- a2 a1))))
             (format " C%s %s %s" (pt (+ a1 bend) c1) (pt (- a2 bend) c2) (pt a2 c2))))
         ;; Where that curve is, across, at A along.
         (curve-at (a a1 c1 a2 c2)
           (let ((low 0.0) (high 1.0) (part (/ (- a a1) (float (- a2 a1)))))
             (dotimes (_ 12)
               (let ((u (/ (+ low high) 2)))
                 (if (< (+ (* 1.5 u (- 1 u)) (* u u u)) part) (setq low u) (setq high u))))
             (+ c1 (* (- c2 c1) low low (- 3 (* 2 low))))))
         (lines (points) (mapconcat (pcase-lambda (`(,a ,c)) (concat " L" (pt a c))) points ""))
         ;; The label with its middle at A along, SIDE of the line at C:
         ;; before it (above, or left of it), after it, or on it.
         (label (a c side)
           ;; Down, kept in its group: an edge from a group in it may leave
           ;; right by the border.
           (when down
             (let ((width (agent-ui-graph--label-width text ctx))
                   (end (+ (c0 frame) (agent-ui-graph--frame-width frame) -2)))
               (pcase side
                 ('on (setq c (max (+ (c0 frame) 2 (/ width 2.0)) (min c (- end (/ width 2.0))))))
                 ('after (when (> (+ c 5 width) end) (setq side 'before))))))
           (pcase side
             ('on (if down (list c (+ a (* 0.28 lh)) "middle" text) (list a (+ c (* 0.28 lh)) "middle" text)))
             ('before (if down (list (- c 5) (+ a (* 0.28 lh)) "end" text) (list a (- c 5) "middle" text)))
             ('after (if down (list (+ c 5) (+ a (* 0.28 lh)) "start" text) (list a (+ c 4 (* 0.62 lh)) "middle" text)))))
         (label-in (d start end c)
           (label (/ (+ (zone frame d start) (zone frame d end)) 2.0) c (if down 'after 'before)))
         (slot (d) (+ (zone frame d #'agent-ui-graph--corridor-slots) (agent-ui-graph--mark-at mark)))
         ;; Out through the borders of CROSSED, each (GROUP . OWN),
         ;; innermost first, from C across: (POINTS . C).
         (leave (c crossed)
           (let ((points nil))
             (pcase-dolist (`(,id . ,own) crossed)
               (let* ((f (gethash id frames)) (d (depth f own)))
                 (unless (= d (agent-ui-graph--frame-last f))
                   (let ((k (turn-out f d)))
                     (push (list k c) points)
                     (setq c (through f c))
                     (push (list k c) points)))
                 (push (list (a-end id) c) points)))
             (cons (nreverse points) c)))
         ;; In through them, to C: the same, the points from the outside in.
         (enter (c crossed)
           (let ((points nil))
             (pcase-dolist (`(,id . ,own) crossed)
               (let* ((f (gethash id frames)) (d (depth f own)))
                 (unless (= d 0)
                   (let ((k (turn-in f d)))
                     (push (list k c) points)
                     (setq c (through f c))
                     (push (list k c) points)))
                 (push (list (a-start id) c) points)))
             (cons points c))))
      (cond
       ((equal from to)
        ;; A loop out into the corridor after its box, back into it (it was a
        ;; line under the box), short of the labels.
        (let* ((c (c-mid from)) (end (a-end from)) (d (depth frame own-from))
               (size (if down (nth 2 (box from)) (nth 3 (box from))))
               ;; A group's no wider than a node's.
               (size (if (gethash from frames) (min size (nth 3 (box from)) 32) size))
               (q (* 0.25 size)) (o (* 0.35 size))
               (reach (+ end (/ (- (zone frame d #'agent-ui-graph--corridor-source) end 2) 0.75)))
               ;; Its head's base: from its tip (on the box's end) toward its
               ;; last control point, the curve's way in there.
               (n (sqrt (+ (expt (- reach end) 2) (expt o 2)))))
          (cons (format "M%s C%s %s %s" (pt end (- c q)) (pt reach (- c q o)) (pt reach (+ c q o))
                        (pt (+ end (* head (/ (- reach end) n))) (+ c q (* head (/ o n)))))
                (and text
                     (let ((a (+ (zone frame d #'agent-ui-graph--corridor-source)
                                 (/ (agent-ui-graph--label-length text ctx down) 2.0))))
                       ;; On the other side of the line out of the box than its label.
                       (if down (label a (- c 9) 'before) (label a (+ c 10) 'after)))))))
       ((not own-from)
        ;; From a group to something in it: from its border, inside.
        (pcase-let* ((c (c-mid to))
                     (`(,points . ,_) (enter c (append in (list (cons group own-to)))))
                     (`(,a1 ,c1) (car points)))
          (cons (concat "M" (pt a1 c1) (lines (cdr points)) (lines (list (list (- (a-start to) head) c))))
                (and text (label (slot -1) c1 'on)))))
       ((not own-to)
        ;; To the group it's in: to its border, inside.
        (pcase-let* ((c (c-mid from))
                     (`(,points . ,c2) (leave c (append out (list (cons group own-from))))))
          (cons (concat "M" (pt (a-end from) c) (lines (butlast points)) (lines (list (list (- (a-end group) head) c2))))
                (and text (label (slot (agent-ui-graph--frame-last frame)) c2 'on)))))
       (t
        (pcase-let* ((d1 (depth frame own-from)) (d2 (depth frame own-to))
                     (`(,before . ,c1) (leave (c-mid from) out))
                     ;; Into its target's middle, as every edge into it: their
                     ;; tips one over the other (beside it, they read as arrows
                     ;; to different places).
                     (`(,after . ,c2) (enter (c-mid to) in))
                     (start (concat "M" (pt (a-end from) (c-mid from)) (lines before)))
                     ;; Its last points: its target's groups' borders and
                     ;; lanes, then its head's base, along its axis.
                     (after (append after (list (list (- (a-start to) head) (c-mid to))))))
          (if (= d2 (1+ d1))
              ;; Curved between the corridor's labels only, straight beside them.
              (let ((a1 (zone frame d1 #'agent-ui-graph--corridor-middle))
                    (a2 (zone frame d1 #'agent-ui-graph--corridor-target)))
                ;; No line from a point to itself: a head on one has no way to go.
                (cons (concat start (if (and (null out) (< (- a1 (a-end from)) 0.1)) "" (lines (list (list a1 c1))))
                              (curve a1 c1 a2 c2)
                              (lines (if (< (- (caar after) a2) 0.1) (cdr after) after)))
                      (and text
                           (pcase (agent-ui-graph--mark-kind mark)
                             ('source (label-in d1 #'agent-ui-graph--corridor-source #'agent-ui-graph--corridor-middle c1))
                             ('target (label-in d1 #'agent-ui-graph--corridor-target #'agent-ui-graph--corridor-in c2))
                             (_ (label (slot d1) (curve-at (slot d1) a1 c1 a2 c2) 'on))))))
            (let* ((lane (agent-ui-graph--mark-lane mark))
                   (c (+ (c0 frame) (car (agent-ui-graph--frame-stack frame)) (agent-ui-graph--lane-at lane)))
                   (k1 (turn-out frame d1)) (k2 (turn-in frame d2)))
              (cons (concat start (lines (list (list k1 c1) (list k1 c) (list k2 c) (list k2 c2))) (lines after))
                    (and text (label (+ (a0 frame) (agent-ui-graph--mark-at mark)) c
                                     (if (agent-ui-graph--lane-first lane) 'before 'after))))))))))))

(defun agent-ui-graph--plate (label ctx)
  "The rectangle LABEL, an edge's (X Y ANCHOR TEXT), is in, for CTX.
As (X Y WIDTH HEIGHT)."
  (pcase-let* ((`(,x ,y ,anchor ,text) label)
               (width (agent-ui-graph--label-width text ctx))
               (lh (plist-get ctx :line-height)))
    (list (- x (pcase anchor ("middle" (/ width 2.0)) ("end" width) (_ 0))) (- y (* 0.62 lh)) width (* 0.8 lh))))


;; ====== IN THE GUI: ALL OF IT ======

(defun agent-ui-graph--gui (props ctx)
  "PROPS' graph as an image fitting CTX's width.
The way it goes; else downwards, if that's no taller than the pane is
wide; shrunk by `agent-ui-graph--min-scale' at most.  Else as text.  With a
viewport, always an image (`agent-ui-graph--in-viewport').  Under it, its
groups' buttons."
  ;; The check makes it a symbol (compared with "down", never true).
  (let ((down (eq (plist-get props :direction) 'down))
        (view (agent-ui-graph--see props)))
    (if-let* (((or (plist-get props :nodes) (plist-get props :groups)))
              (image (cond ((plist-get props :viewport) (agent-ui-graph--in-viewport props view ctx down))
                           ((agent-ui-graph--svg props view ctx down))
                           ((not down)
                            (agent-ui-graph--svg props view ctx t (* (plist-get ctx :char-width) (plist-get ctx :width)))))))
        (concat image (agent-ui-graph--fold-row props view ctx))
      (agent-ui-graph--text props ctx))))

(defun agent-ui-graph--in-viewport (props view ctx down)
  "PROPS' graph, seen as VIEW, in a viewport of CTX's width, as text.
As many lines high as PROPS' :viewport.  DOWN: laid out downwards.  In a
panel, which cuts its images in lines, or a still picture: an image of all
of it in that room, however small.  But CTX's :viewport, given by code
that draws it still, its buttons its own, moves and zooms: a plist, :id
what tells it from the buffer's others, :fold a function that returns what
a click on the group of an id does (a function of no argument, or nil),
:click the same for a node's id, :help what hovering that node says,
:buttons more for its corner (`agent-ui-viewport-text')."
  (let ((width (* (plist-get ctx :char-width) (plist-get ctx :width)))
        (height (* (plist-get ctx :line-height) (plist-get props :viewport)))
        (own (plist-get ctx :viewport)))
    (if (or (plist-get ctx :nested) (and (plist-get ctx :still) (not own)))
        (agent-ui-graph--svg props view ctx down height 0)
      (pcase-let ((`(,svg ,spots ,drawn-width ,drawn-height) (agent-ui-graph--drawing props view ctx down)))
        (agent-ui-viewport-text (or (plist-get own :id) (plist-get ctx :id)) svg ctx
                                :width width :height height :drawn-width drawn-width :drawn-height drawn-height
                                :spots spots :buttons (plist-get own :buttons))))))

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

(defun agent-ui-graph--svg (props view ctx down &optional max-height min-scale)
  "PROPS' graph, seen as VIEW, as an image shrunk to CTX's width.
And to MAX-HEIGHT pixels, if given.  DOWN: laid out downwards.  Nil if it
would be shrunk under MIN-SCALE (`agent-ui-graph--min-scale').  A click
on a folded group's box, or on an open one's title, folds or unfolds it."
  (let* ((frames (make-hash-table :test #'equal))
         (frame (agent-ui-graph--frame nil view ctx down frames))
         (natural-w (agent-ui-graph--frame-width frame))
         (natural-h (agent-ui-graph--frame-height frame))
         (scale (min 1.0 (/ (float (* (plist-get ctx :char-width) (plist-get ctx :width))) (max 1 natural-w))
                     (if max-height (/ (float max-height) (max 1 natural-h)) 1.0))))
    (when (>= scale (or min-scale agent-ui-graph--min-scale))
      (pcase-let* ((`(,svg ,spots . ,_) (agent-ui-graph--drawing props view ctx down frames scale))
                   (image (agent-ui-chart--image svg)))
        (if (and spots (not (plist-get ctx :still)))
            (agent-ui--spots image
                             (mapcar (pcase-lambda (`(,x ,y ,w ,h ,action . ,_))
                                       (list (* scale x) (* scale y) (* scale w) (* scale h) action))
                                     spots)
                             "Click a group's title, or its box: fold or unfold it")
          image)))))

(defun agent-ui-graph--drawing (props view ctx down &optional frames scale)
  "PROPS' graph, seen as VIEW, drawn for CTX: (SVG SPOTS WIDTH HEIGHT).
DOWN: laid out downwards, in FRAMES if it is already.  SVG: svg.el's, its
image SCALE times its size (1).  SPOTS: a folded group's box, an open one's
title, a node CTX gives an action, to click, ((X Y WIDTH HEIGHT ACTION
HELP)...), HELP nil for a group's.  They, and WIDTH and HEIGHT, are in its
own pixels, whatever SCALE."
  (let ((frames (or frames (make-hash-table :test #'equal))))
    (unless (gethash nil frames)
      (agent-ui-graph--frame nil view ctx down frames))
    (let* ((natural-w (agent-ui-graph--frame-width (gethash nil frames)))
           (natural-h (agent-ui-graph--frame-height (gethash nil frames)))
           (scale (or scale 1))
           (cw (plist-get ctx :char-width)) (lh (plist-get ctx :line-height))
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
           ;; Where a click folds or unfolds a group, or acts on a node.
           (spots nil)
           ;; Edges' labels, drawn last, over everything (under the boxes,
           ;; a label wider than its corridor was hidden), each on a plate
           ;; of what's behind it: a line it's on stops round it.
           (labels nil))
      ;; 10 px long, its base 1 px over its line's end (no seam
      ;; between them): HEAD past it.
      (cl-flet ((head (id d &rest look)
                  (dom-node 'marker `((id . ,id) (viewBox . "0 0 10 10")
                                      (refX . ,(number-to-string (- 10 agent-ui-graph--head))) (refY . "5")
                                      (markerUnits . "userSpaceOnUse")
                                      (markerWidth . "10") (markerHeight . "10") (orient . "auto"))
                            (dom-node 'path `((d . ,d) ,@look)))))
        (svg--append svg (dom-node 'defs nil
                                   (head "arrow" "M0,0 L10,5 L0,10 z" `(fill . ,muted))
                                   ;; A dashed edge's: hollow, its outline within the same 10 px.
                                   (head "arrow-dashed" "M1,1 L9,5 L1,9 z"
                                         '(fill . "none") `(stroke . ,muted) '(stroke-width . "1.2")))))
      (agent-ui-graph--place nil 0 0 down frames where)
      (dolist (group open)
        (pcase-let ((`(,x ,y ,w ,h) (gethash (plist-get group :id) where)))
          (svg-rectangle svg x y w h :rx 8 :fill (funcall group-shade group)
                         :stroke (funcall color group muted) :stroke-width (funcall stroke group))))
      (dolist (e (agent-ui-graph--view-edges view))
        (pcase-let ((`(,d . ,label) (agent-ui-graph--edge-path e view frames where ctx down)))
          (svg--append svg (dom-node 'path `((d . ,d) (fill . "none") (stroke . ,muted) (stroke-width . "1.5")
                                             (stroke-linejoin . "round")
                                             ,@(if (eq (plist-get e :line) 'dashed)
                                                   '((stroke-dasharray . "5 4") (marker-end . "url(#arrow-dashed)"))
                                                 '((marker-end . "url(#arrow)"))))))
          (when label
            (push (cons (if-let* ((group (car (agent-ui-graph--way e items))))
                            (funcall group-shade (gethash group items))
                          (funcall shade 0))
                        label)
                  labels))))
      (cl-flet ((spot (item x y w h)
                  (when-let* ((action (agent-ui-graph--toggle ctx (plist-get item :id) (plist-get props :folded))))
                    (push (list x y w h action) spots))))
        (dolist (node (if (agent-ui-graph--view-grouped view) (hash-table-values items) (plist-get props :nodes)))
          (unless (agent-ui-graph--open-p node)
            (pcase-let ((`(,x ,y ,w ,h) (gethash (plist-get node :id) where)))
              (svg-rectangle svg x y w h :rx 6 :fill fill
                             :stroke (funcall color node muted) :stroke-width (funcall stroke node))
              (pcase (plist-get node :kind)
                ('folded (spot node x y w h))
                ;; None (nil): the graph has no groups.
                ((or 'node 'nil)
                 (when-let* ((click (agent-ui-graph--node-spot ctx (plist-get node :id))))
                   (push `(,x ,y ,w ,h ,@click) spots))))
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
      (pcase-dolist (`(,behind . ,label) (nreverse labels))
        (pcase-let ((`(,x ,y ,anchor ,text) label)
                    (`(,left ,top ,w ,h) (agent-ui-graph--plate label ctx)))
          (svg--append svg (dom-node 'path `((class . "plate") (fill . ,behind)
                                             (d . ,(format "M%.1f,%.1f h%.1f v%.1f h-%.1f z" left top w h w)))))
          (agent-ui-chart--svg-text svg ctx text x y :fill (funcall shade 0.8) :text-anchor anchor)))
      (list svg spots natural-w natural-h))))

(agent-ui-define graph
  "A graph: nodes and the edges between them, laid out by itself.
NODES (names, or {\"id\", \"label\", \"status\"}) and EDGES ([from, to], or
{\"from\", \"to\", \"label\", \"back\", \"line\"}); a node only an edge names
is one too.  Laid out in layers: boxes and arrows in the GUI (left to right,
or DIRECTION \"down\"), each node's arrows as text; an edge with BACK true
returns to an earlier node, which stays before the one it leaves; one with
LINE \"dashed\" looks different, for a second kind of edge.  STATUS ok,
error, warning, active colours a node.  GROUPS hold nodes, and other groups:
a titled border round them; an edge may go to a group, or to a node in one.
The user folds one to a box with its COUNT (RET, a click).  A large one:
VIEWPORT, so many lines high, where the user moves it and zooms (a drag, a
pinch, Ctrl+wheel or Cmd+wheel on macOS, keys); without it, it's shrunk to
the pane, or drawn as text when that's too small to read.  For module
dependencies, a state machine, a call graph, a flow with sub-flows."
  :props ((nodes list "The nodes: names, or {\"id\", \"label\", \"status\"}")
          (edges list "The edges: [from, to], or {\"from\", \"to\", \"label\", \"back\", \"line\"}; back true: it returns to an earlier node; line: solid (default) or dashed, for a second kind; a group's id is an end too")
          (groups list "The groups: {\"id\", \"label\", \"status\", \"count\", \"nodes\", \"groups\"}, nodes as in nodes, groups up to 4 deep; count is said when it's folded")
          (folded list "The groups folded, their ids: how they start, then the user's (leave it out of an update)")
          (direction (choice right down) "The way it goes: right (default) or down" :default right)
          (viewport integer "For a large graph: seen in so many lines, to move and zoom (the GUI's; a terminal's is text)"))
  :example (:title "Modules"
            :nodes ("lexer" "parser" (:id "checker" :status "error") "codegen")
            :edges (("lexer" "parser") ("parser" "checker") ("parser" "codegen") ("checker" "codegen")))
  :check #'agent-ui-graph--check
  :text #'agent-ui-graph--text
  :gui #'agent-ui-graph--gui)


(provide 'agent-ui-graph)

;;; agent-ui-graph.el ends here
