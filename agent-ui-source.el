;;; agent-ui-source.el --- Components following a command, a file or a poll  -*- lexical-binding: t; -*-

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

;; Agent UI's sources: a component following a command, a file or a polled
;; command, updated from its output.
;;
;; The agent's tool calls run one after another: a bar it updates itself
;; stands still while it waits on a long command.  Given a source, Emacs does
;; the following instead: a component's "source" is
;;   {"command": "make -j8"}               run by Emacs, in "dir" (default: the
;;                                         agent's directory), its output kept
;;                                         in a log the reply names
;;   {"file": "build.log", "from": "end"}  a file followed as it grows
;;   {"poll": "df -h /", "every": 10}      run every so many seconds
;; with "rules": each line of output that matches a rule's "match" (a regular
;; expression as in grep -E / PCRE: groups, \d \s \w, |, ?, +, *, {n,m})
;; changes the component: "set" (as an update) and "append" (as an append),
;; their strings "$1" (a group: a number if it reads as one), "$0" (the
;; match), or text with $N in it.  "tail": N sets a text component's text to the
;; last N lines; "into": PROP sets PROP to all of them (a diff's diff, as a
;; poll of git diff gives it), or the last N with tail.  When a command ends:
;; "done" (exit 0) or "failed" (else),
;; patches with $code; a progress bar is done or failed by itself.  A poll or
;; a file waits while its canvas is in no window (see WHILE HIDDEN).  A source
;; stops when its component is removed or shown again, or its canvas closed: a
;; command still running is killed, its log deleted; one that ended keeps its
;; log (the agent reads it, its component closed by itself) until its canvas
;; closes.  One that can't run (its dir missing, a command
;; failing to start) stops, its error said in its status (the component shown
;; all the same): it was an error out of the show after the component was in,
;; or a poll's timer failing every time, said running.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-ui-canvas)


;; ====== VARIABLES ======

(defcustom agent-ui-source-log-directory
  (expand-file-name "agent-ui/" temporary-file-directory)
  "Where commands' output is kept, for the agent to read.
Made with mode 700.  One already there that isn't a folder of the user's
own closed to others (a link, someone else's, open to others) isn't used:
logs go in a folder of their own, made once per Emacs."
  :type 'directory :group 'agent-ui)

(defcustom agent-ui-source-file-interval 0.5
  "Seconds between looks at a followed file."
  :type 'number :group 'agent-ui)

(defcustom agent-ui-source-file-chunk (* 256 1024)
  "Bytes of a followed file read at most in one look; the rest the next.
A tail or into without rules starts this far from a big file's end."
  :type 'natnum :group 'agent-ui)

(defcustom agent-ui-source-line-max (* 64 1024)
  "Characters of a line of output at most; a longer one cut into lines.
Its end not come yet, the line isn't kept growing (each chunk would go over
all of it again)."
  :type 'natnum :group 'agent-ui)

(defcustom agent-ui-source-allow 'ask
  "Whether the agent's sources run without asking you.
A command or a poll runs in Emacs, as you: outside the agent's sandbox
and its permission prompts.  A file is read by Emacs, its text given back
to the agent (`agent-ui get').  So:
  `ask': a command or poll, and a file outside the agent's project,
    wait, the component shown with Allow and Deny under it.  Allowed,
    the same command (file) runs unasked again in that canvas; Allow
    all, every source of that canvas does.
  t: they run as the agent asks.
  nil: they don't: such a source refused, said to the agent.
A file in the agent's project is read unasked; a project dashboard's
sources run once you let its code run (agent-ui-dashboards.el)."
  :type '(choice (const :tag "Ask" ask) (const :tag "Run them" t) (const :tag "Never" nil))
  :group 'agent-ui)

(defconst agent-ui-source--keys
  '(:command :file :poll :dir :every :rules :match :set :append :tail :into :done :failed :from)
  "What a source may have.")

(cl-defstruct (agent-ui-source--state (:constructor agent-ui-source--make-state))
  "A source following, for a component of a canvas."
  kind what dir every rules tail into done failed process timer log (partial "") lines exit error
  (count 0) offset flush waiting within missed)

(defvar-local agent-ui-source--states nil
  "In a canvas: its sources, by component id.")

(defvar-local agent-ui-source--allowed nil
  "In a canvas: what the user let its sources run, asked.
A list of (KIND . WHAT), a command, poll or file each; t in it: all.")

(defvar-local agent-ui-source--logs nil
  "In a canvas: the logs of its ended commands whose components went.
Kept for the agent to read, deleted with the canvas.")

;; ====== REGULAR EXPRESSIONS ======

(defun agent-ui-source--class (pcre i)
  "Return PCRE's bracket class starting at I (its [) as an Emacs one.
That is (TEXT . END), END just past its ].  Its members gathered: an
escaped ] first, an escaped ^ and - last (where Emacs takes them as themselves),
\\d \\s \\w as their characters, [:alpha:] as it is."
  (let ((n (length pcre)) (members nil) (negated nil) (bracket nil) (caret nil) (hyphen nil)
        (i (1+ i)) (end nil))
    (when (and (< i n) (eq (aref pcre i) ?^))
      (setq negated t) (cl-incf i))
    ;; A ] first is itself.
    (when (and (< i n) (eq (aref pcre i) ?\]))
      (setq bracket t) (cl-incf i))
    (while (and (not end) (< i n))
      (let ((c (aref pcre i)))
        (cond
         ((and (eq c ?\\) (< (1+ i) n))
          (cl-incf i)
          (pcase (aref pcre i)
            (?\] (setq bracket t))
            (?- (setq hyphen t))
            (?^ (setq caret t))
            (?d (push "0-9" members))
            (?s (push " \t\n\r\f" members))
            (?w (push "[:alnum:]_" members))
            (?t (push "\t" members)) (?n (push "\n" members)) (?r (push "\r" members))
            (d (push (string d) members)))
          (cl-incf i))
         ;; [:alpha:] whole.
         ((and (eq c ?\[) (< (1+ i) n) (eq (aref pcre (1+ i)) ?:)
               (string-match ":\\]" pcre (+ i 2)))
          (push (substring pcre i (match-end 0)) members)
          (setq i (match-end 0)))
         ((eq c ?\]) (setq end (1+ i)))
         (t (push (string c) members) (cl-incf i)))))
    (cons (concat "[" (if negated "^" "") (if bracket "]" "")
                  (apply #'concat (nreverse members))
                  (if caret "^" "") (if hyphen "-" "") "]")
          (or end n))))

(defun agent-ui-source-regexp (pcre)
  "Return PCRE as an Emacs regexp.
PCRE's common part: grep -E's, with \\d \\s \\w \\b (?:...)."
  (let ((i 0) (n (length pcre)) (out nil))
    (while (< i n)
      (let ((c (aref pcre i)))
        (cond
         ((and (eq c ?\\) (< (1+ i) n))
          (cl-incf i)
          (let ((d (aref pcre i)))
            (push (pcase d
                    (?d "[0-9]")
                    (?D "[^0-9]")
                    (?s "[[:space:]]")
                    (?S "[^[:space:]]")
                    (?w "[[:alnum:]_]")
                    (?W "[^[:alnum:]_]")
                    (?b "\\b")
                    (?t "\t") (?n "\n") (?r "\r")
                    ;; An escaped character: itself.
                    (_ (regexp-quote (string d))))
                  out))
          (cl-incf i))
         ((eq c ?\[)
          (let ((class (agent-ui-source--class pcre i)))
            (push (car class) out)
            (setq i (cdr class))))
         (t
          (push (pcase c
                  (?\( (if (and (< (+ i 2) n) (eq (aref pcre (1+ i)) ??) (eq (aref pcre (+ i 2)) ?:))
                           (progn (cl-incf i 2) "\\(?:")
                         "\\("))
                  (?\) "\\)")
                  (?| "\\|")
                  (?{ "\\{")
                  (?} "\\}")
                  (_ (string c)))
                out)
          (cl-incf i)))))
    (apply #'concat (nreverse out))))

(defun agent-ui-source--nested-repeat (pcre)
  "Where PCRE repeats a group that repeats inside: the repeat's index, or nil.
As (\\w+\\s?)* or (a*)*b: such a regexp backtracks exponentially on a
line it doesn't match, each character more doubling the time (21 s on 33
characters), in a process filter or a timer, where quitting is inhibited."
  (let ((i 0) (n (length pcre))
        ;; Each open group: whether something in it repeats, so far.
        (groups nil)
        ;; Whether what's just before (a group closed) repeats inside.
        (inner nil)
        (found nil))
    (while (and (< i n) (not found))
      (let ((c (aref pcre i)))
        (cond
         ((and (eq c ?\\) (< (1+ i) n)) (setq inner nil i (+ i 2)))
         ((eq c ?\[) (setq inner nil i (cdr (agent-ui-source--class pcre i))))
         ((eq c ?\() (push nil groups) (setq inner nil i (1+ i)))
         ((eq c ?\))
          (setq inner (pop groups) i (1+ i))
          ;; Its group repeats inside too.
          (when (and inner groups) (setcar groups t)))
         ((memq c '(?* ?+ ?{))
          (if inner
              (setq found i)
            (when groups (setcar groups t))
            (setq inner nil
                  i (if (and (eq c ?{) (string-match "}" pcre i)) (match-end 0) (1+ i)))))
         (t (setq inner nil i (1+ i))))))
    found))

;; ====== CHECKING A SOURCE ======

(defun agent-ui-source--patch (value what)
  "Return VALUE, failing unless it is nil or an object, naming WHAT."
  (unless (or (null value) (agent-ui--plist-p value))
    (agent-ui--fail "source: %s must be an object of properties, not %s" what (agent-ui--show-value value)))
  value)

(defun agent-ui-source--rule (rule index)
  "Check RULE (:match :set :append), its match as an Emacs regexp.
INDEX is its number, for the errors."
  (unless (agent-ui--plist-p rule)
    (agent-ui--fail "source: rule %d must be {\"match\": ..., \"set\"/\"append\": ...}" index))
  (cl-loop for (k _) on rule by #'cddr
           unless (memq k '(:match :set :append))
           do (agent-ui--fail "source: rule %d has %s: a rule has match, set, append"
                              index (agent-ui--show-value (substring (symbol-name k) 1))))
  (let ((match (plist-get rule :match)))
    (unless (stringp match)
      (agent-ui--fail "source: rule %d has no match (a regular expression)" index))
    (unless (or (plist-get rule :set) (plist-get rule :append))
      (agent-ui--fail "source: rule %d changes nothing: give set or append" index))
    (when (agent-ui-source--nested-repeat match)
      (agent-ui--fail "source: rule %d's match %S repeats a group that repeats inside, as (\\w+\\s?)*: on a line it doesn't match, that takes minutes, Emacs frozen; repeat one thing (a class: [\\w\\s]*), not a group of repeats"
                      index match))
    (let ((regexp (agent-ui-source-regexp match)))
      (condition-case err
          (string-match-p regexp "")
        (invalid-regexp
         (agent-ui--fail "source: rule %d's match %S isn't a regular expression: %s"
                         index match (cadr err))))
      (list :regexp regexp
            :set (agent-ui-source--patch (plist-get rule :set) "set")
            :append (agent-ui-source--patch (plist-get rule :append) "append")))))

(defun agent-ui-source-check (source)
  "Check SOURCE (a component's :source), as an `agent-ui-source--state'.
Not started.  Signals `agent-ui-error' saying what's wrong."
  (unless (agent-ui--plist-p source)
    (agent-ui--fail "source: give an object: {\"command\": ...}, {\"file\": ...} or {\"poll\": ...}"))
  (cl-loop for (k _) on source by #'cddr
           unless (memq k agent-ui-source--keys)
           do (agent-ui--fail "source: unknown key %s; its keys: command, file, poll, dir, every, rules, match, set, append, tail, into, done, failed, from"
                              (agent-ui--show-value (substring (symbol-name k) 1))))
  (let* ((kinds (seq-filter (lambda (k) (plist-get source k)) '(:command :file :poll)))
         (kind (car kinds))
         (what (plist-get source kind))
         (tail (plist-get source :tail))
         (every (plist-get source :every))
         (rules (if (plist-get source :rules)
                    (plist-get source :rules)
                  (when (or (plist-get source :match) (plist-get source :set) (plist-get source :append))
                    (list (list :match (plist-get source :match) :set (plist-get source :set)
                                :append (plist-get source :append)))))))
    (unless (= (length kinds) 1)
      (agent-ui--fail "source: give one of command, file, poll"))
    (unless (and (stringp what) (not (string-empty-p what)))
      (agent-ui--fail "source: %s must be text" (substring (symbol-name kind) 1)))
    (when (and (plist-get source :rules) (plist-get source :match))
      (agent-ui--fail "source: give rules, or one rule's match, set, append: not both"))
    (unless (or rules tail (plist-get source :into) (eq kind :command))
      (agent-ui--fail "source: give rules (or tail, into): what of its output changes the component?"))
    (when (and (plist-get source :into)
               (not (and (stringp (plist-get source :into))
                         (string-match-p "\\`[a-z][a-z0-9-]*\\'" (plist-get source :into)))))
      (agent-ui--fail "source: into names a property: \"diff\", \"text\""))
    (when (and tail (not (and (integerp tail) (<= 1 tail 200))))
      (agent-ui--fail "source: tail is how many lines, 1 to 200"))
    (when (and every (not (and (numberp every) (>= every 1))))
      (agent-ui--fail "source: every is seconds, 1 or more"))
    (when (and every (not (eq kind :poll)))
      (agent-ui--fail "source: every is a poll's"))
    (when (and (or (plist-get source :done) (plist-get source :failed)) (not (eq kind :command)))
      (agent-ui--fail "source: done and failed are a command's"))
    (when (and (plist-get source :from) (not (member (plist-get source :from) '("start" "end"))))
      (agent-ui--fail "source: from is start or end"))
    (agent-ui-source--make-state
     :kind (intern (substring (symbol-name kind) 1))
     :what what
     :dir (let ((dir (plist-get source :dir)))
            (and (stringp dir) (file-name-as-directory (expand-file-name dir))))
     :rules (cl-loop for rule in rules for i from 1 collect (agent-ui-source--rule rule i))
     :tail tail
     :into (plist-get source :into)
     :done (agent-ui-source--patch (plist-get source :done) "done")
     :failed (agent-ui-source--patch (plist-get source :failed) "failed")
     :offset (if (equal (plist-get source :from) "end") 'end 0)
     :every (or every 5))))


;; ====== FROM OUTPUT TO CHANGES ======

(defun agent-ui-source--value (text)
  "TEXT, a group's: a number if it reads as one."
  (cond ((null text) nil)
        ((string-match-p "\\`-?[0-9]+\\(?:\\.[0-9]+\\)?\\'" text) (string-to-number text))
        (t text)))

(defun agent-ui-source--fill (template groups)
  "TEMPLATE with GROUPS (an alist: \"0\"... \"9\", \"code\" to text) in it:
a string that's only \"$N\" its value, $N in other text replaced; objects and
arrays filled through."
  (cond
   ((stringp template)
    (if (string-match "\\`\\$\\([0-9]\\|code\\)\\'" template)
        (agent-ui-source--value (cdr (assoc (match-string 1 template) groups)))
      (replace-regexp-in-string "\\$\\([0-9]\\|code\\)"
                                (lambda (m) (or (cdr (assoc (substring m 1) groups)) ""))
                                template t t)))
   ((agent-ui--plist-p template)
    (cl-loop for (k v) on template by #'cddr nconc (list k (agent-ui-source--fill v groups))))
   ((consp template) (mapcar (lambda (v) (agent-ui-source--fill v groups)) template))
   (t template)))

(defun agent-ui-source--groups (line)
  "The last match's groups in LINE, as `agent-ui-source--fill' takes them."
  (cl-loop for i from 0 to 9
           collect (cons (number-to-string i) (match-string i line))))

(defun agent-ui-source--apply (state lines)
  "Return LINES through STATE's rules: (SET . APPEND).
The patches they make (a later line's set over an earlier's; appends
added up, each property's values pushed, in order again at the end)."
  (let ((set nil) (append nil)
        ;; As grep -E matches: case counts.
        (case-fold-search nil))
    (dolist (line lines)
      (dolist (rule (agent-ui-source--state-rules state))
        ;; C-g can stop a match that takes too long (one the check let
        ;; through): in a filter or a timer, quitting is inhibited.
        (when (let ((inhibit-quit nil)) (string-match (plist-get rule :regexp) line))
          (let ((groups (agent-ui-source--groups line)))
            (when-let* ((s (plist-get rule :set)))
              (cl-loop for (k v) on (agent-ui-source--fill s groups) by #'cddr
                       do (setq set (plist-put set k v))))
            (when-let* ((a (plist-get rule :append)))
              (cl-loop for (k v) on (agent-ui-source--fill a groups) by #'cddr
                       do (let ((values (plist-get append k)))
                            (dolist (value (if (listp v) v (list v)))
                              (push value values))
                            (setq append (plist-put append k values)))))))))
    (cons set (cl-loop for (k v) on append by #'cddr nconc (list k (nreverse v))))))

(defun agent-ui-source--change (canvas id set append)
  "Component ID of CANVAS changed by SET (an update) and APPEND."
  (when set (agent-ui-update id set :canvas canvas))
  (when append (agent-ui-append id append :canvas canvas)))

(defun agent-ui-source--state (canvas id)
  "Return component ID's source state in CANVAS, or nil."
  (and (buffer-live-p canvas)
       (with-current-buffer canvas
         (and agent-ui-source--states (gethash id agent-ui-source--states)))))

(defun agent-ui-source--lines (state text final)
  "Return TEXT's complete lines, after STATE's partial line (all if FINAL).
Its line ends searched for in TEXT alone; the partial line left, past
`agent-ui-source-line-max' characters, cut into lines."
  (let ((partial (agent-ui-source--state-partial state))
        (separators "\r\n\\|[\r\n]"))
    (if final
        (progn (setf (agent-ui-source--state-partial state) "")
               (seq-remove #'string-empty-p (split-string (concat partial text) separators)))
      (let ((end nil) (lines nil))
        (while (string-match separators text (or end 0))
          (setq end (match-end 0)))
        (when end
          (setq lines (butlast (split-string (concat partial (substring text 0 end)) separators))
                partial ""))
        (let* ((rest (concat partial (substring text (or end 0))))
               (limit (max 1 agent-ui-source-line-max))
               (i 0)
               (cut nil))
          (while (> (- (length rest) i) limit)
            (push (substring rest i (+ i limit)) cut)
            (cl-incf i limit))
          (setf (agent-ui-source--state-partial state) (substring rest i))
          (nconc lines (nreverse cut)))))))

(defun agent-ui-source--kept (state set)
  "SET with STATE's kept lines in its tail or into property.
They are kept newest first: the last N (tail), or 5000, in order."
  (let* ((n (or (agent-ui-source--state-tail state) 5000))
         (cell (nthcdr (1- n) (agent-ui-source--state-lines state))))
    (when (timerp (agent-ui-source--state-flush state))
      (cancel-timer (agent-ui-source--state-flush state)))
    (setf (agent-ui-source--state-flush state) nil)
    (when cell (setcdr cell nil))
    (plist-put set (intern (concat ":" (or (agent-ui-source--state-into state) "text")))
               (string-join (reverse (agent-ui-source--state-lines state)) "\n"))))

(defun agent-ui-source--flush (canvas id state)
  "Apply STATE's tail or into to component ID in CANVAS, if still its source."
  (setf (agent-ui-source--state-flush state) nil)
  (when (agent-ui-source--current-p canvas id state)
    (condition-case err
        (agent-ui-update id (agent-ui-source--kept state nil) :canvas canvas)
      (error (setf (agent-ui-source--state-error state) (agent-ui-error-message err))))))

(defun agent-ui-source--feed (canvas id text &optional final)
  "Feed TEXT, more of the output of component ID's source in CANVAS.
Its complete lines (all of them if FINAL) go through the rules, the
component changed.  A command's tail or into is applied at most every
`agent-ui-redraw-delay' seconds (it's all its lines joined again), at once
when FINAL."
  (when-let* ((state (agent-ui-source--state canvas id)))
    (let ((lines (agent-ui-source--lines state text final)))
      (cl-incf (agent-ui-source--state-count state) (length lines))
      (condition-case err
          (pcase-let ((`(,set . ,append) (agent-ui-source--apply state lines)))
            ;; tail: the last lines; into: all of them (the latest 5000), into
            ;; that property (text by default).
            (when (and (or (agent-ui-source--state-tail state) (agent-ui-source--state-into state))
                       (or lines final))
              (setf (agent-ui-source--state-lines state)
                    (nconc (reverse lines) (agent-ui-source--state-lines state)))
              (cond
               ;; A file's look: once in a while already.
               ((or final (eq (agent-ui-source--state-kind state) 'file))
                (setq set (agent-ui-source--kept state set)))
               ((not (agent-ui-source--state-flush state))
                (setf (agent-ui-source--state-flush state)
                      (run-with-timer agent-ui-redraw-delay nil
                                      #'agent-ui-source--flush canvas id state)))))
            (agent-ui-source--change canvas id set append))
        (error (setf (agent-ui-source--state-error state) (agent-ui-error-message err)))))))

;; ====== FOLLOWING ======

(defun agent-ui-source--log (text log)
  "Append TEXT to the file LOG, if any.
Not if LOG was replaced by a link: it isn't written through."
  (when (and log (not (file-symlink-p log)))
    (let ((coding-system-for-write 'utf-8))
      (write-region text nil log t 'silent))))

(defun agent-ui-source--component-type (canvas id)
  "Return the type of component ID in CANVAS, or nil."
  (ignore-error agent-ui-error (plist-get (agent-ui-get id :canvas canvas) :type)))

(defun agent-ui-source--exited (canvas id code)
  "Handle component ID's command in CANVAS ended with CODE.
Its last lines, then its done or failed patch (a progress bar's own if
none)."
  (when-let* ((state (agent-ui-source--state canvas id)))
    (agent-ui-source--feed canvas id "" t)
    (setf (agent-ui-source--state-exit state) code
          (agent-ui-source--state-process state) nil)
    (let* ((progress (equal (agent-ui-source--component-type canvas id) "progress"))
           (patch (if (zerop code)
                      (or (agent-ui-source--state-done state)
                          (and progress '(:status "done")))
                    (or (agent-ui-source--state-failed state)
                        (and progress '(:status "failed" :label "exited with $code"))))))
      (when patch
        (condition-case err
            (agent-ui-update id (agent-ui-source--fill patch (list (cons "code" (number-to-string code))))
                             :canvas canvas)
          (error (setf (agent-ui-source--state-error state) (agent-ui-error-message err))))))))

(defun agent-ui-source--current-p (canvas id state)
  "Return non-nil while STATE is component ID's source in CANVAS.
Not stopped, not started again since."
  (eq (agent-ui-source--state canvas id) state))

(defun agent-ui-source--run (canvas id state command &optional on-exit)
  "Run COMMAND for component ID's STATE (in its dir) in CANVAS.
Its output fed (and logged), ON-EXIT called with its exit code; neither
once STATE stopped.
Output can come late: an exited command's last output is read when any
process is deleted (stopping another source), after its own source
stopped; it would have written its log again, once deleted, or fed the
component's next source."
  (let* ((default-directory (or (agent-ui-source--state-dir state) default-directory))
         (process
          (make-process
           :name (format "agent-ui-%s" id)
           :command (list shell-file-name shell-command-switch command)
           :connection-type 'pipe :noquery t
           :coding 'utf-8
           :filter (lambda (_process output)
                     (when (agent-ui-source--current-p canvas id state)
                       (agent-ui-source--log output (agent-ui-source--state-log state))
                       (agent-ui-source--feed canvas id output)))
           :sentinel (lambda (process _event)
                       (when (and on-exit
                                  (memq (process-status process) '(exit signal))
                                  (agent-ui-source--current-p canvas id state))
                         (funcall on-exit (process-exit-status process)))))))
    (setf (agent-ui-source--state-process state) process)
    process))

(defun agent-ui-source--failed (state err)
  "STATE's source can't go on (ERR, an error): stopped, ERR its error."
  (when (timerp (agent-ui-source--state-timer state))
    (cancel-timer (agent-ui-source--state-timer state)))
  (setf (agent-ui-source--state-timer state) nil
        (agent-ui-source--state-process state) nil
        (agent-ui-source--state-error state)
        (concat "source: " (if (eq (car err) 'agent-ui-error) (agent-ui-error-message err) (error-message-string err)))))

(defun agent-ui-source--poll (canvas id)
  "Poll component ID's source in CANVAS once (not while the last one runs).
Not while CANVAS is hidden: missed, polled once it's shown
\(`agent-ui-source--shown').  Failing to run (its dir gone): stopped, said
\(`agent-ui-source--failed')."
  (when-let* ((state (agent-ui-source--state canvas id)))
    (cond
     ((agent-ui-source--hidden-p canvas) (setf (agent-ui-source--state-missed state) t))
     ((process-live-p (agent-ui-source--state-process state)))
     (t
      (setf (agent-ui-source--state-missed state) nil
            ;; Each run's lines: its tail its own.
            (agent-ui-source--state-lines state) nil)
      (condition-case err
          (progn
            (agent-ui-source--check-dir state)
            (agent-ui-source--run canvas id state (agent-ui-source--state-what state)
                                  (lambda (code)
                                    (agent-ui-source--feed canvas id "" t)
                                    (setf (agent-ui-source--state-exit state) code))))
        (error (agent-ui-source--failed state err)))))))

(defun agent-ui-source--look (canvas id)
  "Look at component ID's file in CANVAS, what it gained since the last look, fed.
Not while CANVAS is hidden: missed, looked at once it's shown
\(`agent-ui-source--shown'), what it gained meanwhile fed then.  Unreadable:
said, looked at again next time."
  (when-let* ((state (agent-ui-source--state canvas id)))
    (setf (agent-ui-source--state-missed state) (agent-ui-source--hidden-p canvas))
    ;; From its end: its end taken now all the same, what comes after it new.
    (when (or (not (agent-ui-source--state-missed state)) (eq (agent-ui-source--state-offset state) 'end))
      (condition-case err
          (agent-ui-source--look-1 canvas id state)
        (error (setf (agent-ui-source--state-error state)
                     (concat "source: " (error-message-string err))))))))

(defun agent-ui-source--look-1 (canvas id state)
  "Look at component ID's file in CANVAS, of STATE (`agent-ui-source--look')."
  (let* ((file (expand-file-name (agent-ui-source--state-what state)
                                 (agent-ui-source--state-dir state)))
         (size (progn
                 ;; Read unasked for being in the agent's project: kept in it
                 ;; (made a link to a file outside since, it's not read).
                 (when-let* ((root (agent-ui-source--state-within state)))
                   (unless (file-in-directory-p file root)
                     (agent-ui--fail "%s leads outside the agent's project now: not read" file)))
                 (file-attribute-size (file-attributes file))))
         (offset (agent-ui-source--state-offset state)))
    (cond
     ;; Not there yet: from its start, once it is (its first output is new).
     ((null size) (setf (agent-ui-source--state-offset state) 0))
     ;; From its end: what's there now doesn't count.
     ((eq offset 'end) (setf (agent-ui-source--state-offset state) size))
     (t
      ;; Truncated (written again): from its start.
      (when (< size offset) (setq offset 0))
      (let* ((chunk (max 4 agent-ui-source-file-chunk))
             ;; A tail or into without rules: only its last lines count, read
             ;; from near its end, not all of a big file.
             (skip (and (> (- size offset) chunk)
                        (null (agent-ui-source--state-rules state))
                        (or (agent-ui-source--state-tail state) (agent-ui-source--state-into state)))))
        (when skip
          (setq offset (- size chunk))
          (setf (agent-ui-source--state-partial state) ""
                (agent-ui-source--state-lines state) nil))
        (setf (agent-ui-source--state-offset state) offset)
        (when (> size offset)
          ;; At most a slice of its bytes (the rest next time), decoded up to
          ;; its last whole character: one written in two goes (or cut at the
          ;; slice's end) is read whole next time, not as raw bytes.
          (let* ((bytes (with-temp-buffer
                          (set-buffer-multibyte nil)
                          (insert-file-contents-literally file nil offset (min size (+ offset chunk)))
                          (buffer-string)))
                 ;; From near its end: from its first whole line.
                 (start (if (and skip (string-match "\r\n\\|[\r\n]" bytes)) (match-end 0) 0))
                 (whole (agent-ui-source--utf-8-whole bytes)))
            (setf (agent-ui-source--state-offset state) (+ offset whole))
            (when (> whole start)
              (agent-ui-source--feed canvas id
                                     (decode-coding-string (substring bytes start whole) 'utf-8))))))))))

(defun agent-ui-source--utf-8-whole (bytes)
  "Return how many of BYTES (UTF-8) end on a whole character.
All but the start of a character still being written."
  (let* ((n (length bytes))
         (i (1- n)))
    ;; Back over its continuation bytes (at most 3) to the one starting it.
    (while (and (>= i 0) (> i (- n 4)) (= (logand (aref bytes i) #xC0) #x80))
      (setq i (1- i)))
    (if (< i 0)
        n
      (let* ((lead (aref bytes i))
             (length (cond ((< lead #x80) 1)
                           ((= (logand lead #xE0) #xC0) 2)
                           ((= (logand lead #xF0) #xE0) 3)
                           ((= (logand lead #xF8) #xF0) 4)
                           (t 1))))
        (if (< (- n i) length) i n)))))

;; WHILE HIDDEN
;; A poll's command and a file's look, every few seconds, were each a change
;; for a canvas no one saw: drawn, saved, its pane measured.  While its canvas
;; is in no window (its pane closed, another workspace's), its polls and
;; looks are missed; shown again, each one missed is done at once.  A command
;; goes on (it runs once; its output isn't asked for again).
(defun agent-ui-source--hidden-p (canvas)
  "Non-nil if CANVAS is in no window: its polls and file looks wait."
  (not (get-buffer-window canvas t)))

(defun agent-ui-source--shown (window)
  "WINDOW shows a canvas now (its `window-buffer-change-functions'):
the polls and looks its sources missed while it was hidden, done."
  (when-let* ((canvas (window-buffer window))
              (states (buffer-local-value 'agent-ui-source--states canvas)))
    (maphash (lambda (id state)
               (when (agent-ui-source--state-missed state)
                 ;; Out of redisplay, which runs this.
                 (run-with-timer 0 nil (if (eq (agent-ui-source--state-kind state) 'poll)
                                           #'agent-ui-source--poll
                                         #'agent-ui-source--look)
                                 canvas id)))
             states)))

(defun agent-ui-source-stop (id)
  "Stop component ID's source, in the current canvas.
A command that ended: its log kept until the canvas is killed (the agent
was told to read it); one still running: killed, its log deleted (they
stayed in the temporary folder, every command's)."
  (when-let* ((state (and agent-ui-source--states (gethash id agent-ui-source--states))))
    ;; No longer its source before its process ends: its sentinel, run
    ;; by `delete-process', would mark the component replacing it failed.
    (remhash id agent-ui-source--states)
    (when (process-live-p (agent-ui-source--state-process state))
      (delete-process (agent-ui-source--state-process state)))
    (dolist (timer (list (agent-ui-source--state-timer state) (agent-ui-source--state-flush state)))
      (when (timerp timer) (cancel-timer timer)))
    (when-let* ((log (agent-ui-source--state-log state)))
      (if (agent-ui-source--state-exit state)
          (push log agent-ui-source--logs)
        (ignore-error file-error (delete-file log))))))

(defun agent-ui-source--closed ()
  "The current canvas killed: its sources stopped, its commands' logs deleted."
  (when agent-ui-source--states
    (dolist (id (hash-table-keys agent-ui-source--states))
      (agent-ui-source-stop id)))
  (dolist (log agent-ui-source--logs)
    (ignore-error file-error (delete-file log)))
  (setq agent-ui-source--logs nil))

(defvar agent-ui-source--private-log-directory nil
  "The folder made for commands' logs, `agent-ui-source-log-directory' not used.")

(defun agent-ui-source--private-directory-p (dir)
  "Whether DIR is a folder (not a link) of the user's own, closed to others."
  (let ((attributes (file-attributes (directory-file-name dir) 'integer)))
    (and (eq (file-attribute-type attributes) t)
         (eql (file-attribute-user-id attributes) (user-uid))
         (zerop (logand (file-modes (directory-file-name dir) 'nofollow) #o077)))))

(defun agent-ui-source--log-directory ()
  "The folder commands' logs go in, the user's own, closed to others.
`agent-ui-source-log-directory', made with mode 700 if it isn't there; if
it's there but not private (another user could have made it first, put a
link in place of a log), one made once per Emacs."
  (let ((dir (file-name-as-directory agent-ui-source-log-directory)))
    (with-file-modes #o700
      ;; Not there: made (a link to nowhere there: refused, not used).
      (ignore-error file-error (make-directory dir t))
      (if (agent-ui-source--private-directory-p dir)
          dir
        (let ((own agent-ui-source--private-log-directory))
          ;; Made by `make-temp-file', private; checked again it's still a folder.
          (unless (and own (file-directory-p own) (not (file-symlink-p (directory-file-name own))))
            (setq own (file-name-as-directory (make-temp-file "agent-ui-" t))
                  agent-ui-source--private-log-directory own))
          own)))))

(defun agent-ui-source--check-dir (state)
  "An error if STATE's command's directory isn't there."
  (let ((dir (agent-ui-source--state-dir state)))
    (unless (file-directory-p dir)
      (agent-ui--fail "no directory %s to run %s in" (directory-file-name dir)
                      (agent-ui--show-value (agent-ui-source--state-what state))))))

(defun agent-ui-source--start (id component)
  "Make component ID (shown in the current canvas) follow its :source.
COMPONENT is its props; if it has a source, the one it followed before is
stopped.  The agent's, it may wait for the user's yes first
\(`agent-ui-source--permission')."
  (agent-ui-source-stop id)
  (when-let* ((source (plist-get component :source)))
    (let ((state (agent-ui-source-check source))
          (canvas (current-buffer)))
      (unless agent-ui-source--states
        (setq agent-ui-source--states (make-hash-table :test #'equal))
        ;; After its components are stopped (`agent-ui--stop-timers').
        (add-hook 'kill-buffer-hook #'agent-ui-source--closed 90 t)
        (add-hook 'window-buffer-change-functions #'agent-ui-source--shown nil t))
      (unless (agent-ui-source--state-dir state)
        (setf (agent-ui-source--state-dir state) (file-name-as-directory default-directory)))
      (puthash id state agent-ui-source--states)
      (pcase (agent-ui-source--permission state)
        ;; Drawn again, its question under it (it's drawn before its source
        ;; starts).
        ('ask (setf (agent-ui-source--state-waiting state) t)
              (agent-ui--dirty (list id)))
        ('nil (setf (agent-ui-source--state-error state)
                    (format "source: not run: Emacs doesn't run or read %s for the agent (agent-ui-source-allow is nil)"
                            (if (eq (agent-ui-source--state-kind state) 'file)
                                "files outside its project"
                              "commands"))))
        (_ (agent-ui-source--begin canvas id state))))))

(defun agent-ui-source--begin (canvas id state)
  "Start component ID's source in CANVAS (the current buffer), of STATE.
Not run: said in its status, the component shown all the same."
  (condition-case err
      (pcase (agent-ui-source--state-kind state)
        ('command
         (agent-ui-source--check-dir state)
         (setf (agent-ui-source--state-log state)
               ;; A key's / (a component in a section) isn't a folder.
               (make-temp-file (expand-file-name (format "%s-" (string-replace "/" "@" id))
                                                 (agent-ui-source--log-directory))
                               nil ".log"))
         (agent-ui-source--run canvas id state (agent-ui-source--state-what state)
                               (lambda (code) (agent-ui-source--exited canvas id code))))
        ('file
         (setf (agent-ui-source--state-timer state)
               (run-with-timer 0 agent-ui-source-file-interval #'agent-ui-source--look canvas id)))
        ('poll
         (agent-ui-source--check-dir state)
         (setf (agent-ui-source--state-timer state)
               (run-with-timer 0 (agent-ui-source--state-every state) #'agent-ui-source--poll canvas id))))
    (error (agent-ui-source--failed state err))))


;; ====== THE USER'S YES ======
;; What the agent asks Emacs to run or read for it (`agent-ui--from-agent':
;; its request) is outside its sandbox and its permission prompts: Emacs
;; runs it as the user.  So a command or poll, and a file outside its
;; project, wait for the user's yes, the component shown with Allow and
;; Deny under it (`agent-ui-source-allow').  Lisp's own sources (a trusted
;; dashboard's script, a package's) run unasked.

(defun agent-ui-source--file (state)
  "STATE's file, its true name."
  (file-truename (expand-file-name (agent-ui-source--state-what state) (agent-ui-source--state-dir state))))

(defun agent-ui-source--asked (state)
  "What a yes for STATE's source lets run: (KIND . WHAT), a file's true name."
  (cons (agent-ui-source--state-kind state)
        (if (eq (agent-ui-source--state-kind state) 'file)
            (agent-ui-source--file state)
          (agent-ui-source--state-what state))))

(defun agent-ui-source--permission (state)
  "Whether STATE's source runs, in the current canvas: t, `ask' or nil.
Lisp's, or let run by the user (`agent-ui-source--allowed'), or a file in
the agent's project: t (the file kept in it: `agent-ui-source--look-1').
Else `agent-ui-source-allow': ask, run them, or nil."
  (cond
   ((not agent-ui--from-agent) t)
   ((or (memq t agent-ui-source--allowed) (member (agent-ui-source--asked state) agent-ui-source--allowed)) t)
   ((and (eq (agent-ui-source--state-kind state) 'file)
         (let ((root (agent-ui--agent-project)))
           (when (and root (file-in-directory-p (agent-ui-source--file state) root))
             (setf (agent-ui-source--state-within state) root)
             t))))
   ((eq agent-ui-source-allow t) t)
   ((eq agent-ui-source-allow 'ask) 'ask)))

(defun agent-ui-source--visible (text)
  "TEXT with what hides in it shown: control and bidi characters as \\uXXXX.
A command asked about is read as it runs: a carriage return or a
right-to-left override hid its end."
  (replace-regexp-in-string
   "[[:cntrl:]\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]"
   (lambda (c) (format "\\u%04x" (string-to-char c)))
   text t t))

(defun agent-ui-source--question (state)
  "What STATE's source asks the user, its command or file whole."
  (let ((what (agent-ui-source--visible (agent-ui-source--state-what state)))
        (dir (abbreviate-file-name (directory-file-name (agent-ui-source--state-dir state)))))
    (pcase (agent-ui-source--state-kind state)
      ('command (format "The agent asks Emacs to run, in %s: %s" dir what))
      ('poll (format "The agent asks Emacs to run every %gs, in %s: %s"
                     (agent-ui-source--state-every state) dir what))
      (_ (format "The agent asks Emacs to read for it, outside its project: %s"
                 (abbreviate-file-name (agent-ui-source--file state)))))))

(defun agent-ui-source--footer (id &optional width)
  "Component ID's source waiting for the user's yes: lines under it.
What it runs (or reads) whole, then Allow, Allow all here and Deny
\(`agent-ui-footer-functions'), WIDTH wide at most."
  (when-let* ((state (and agent-ui-source--states (gethash id agent-ui-source--states)))
              ((agent-ui-source--state-waiting state)))
    (let ((canvas (current-buffer))
          (question (concat "⏸ " (agent-ui-source--question state))))
      (concat
       (propertize (if width (agent-ui-wrap question width) question) 'face 'agent-ui-warning)
       "\n"
       (agent-ui-button-row
        (list (agent-ui-button (propertize "⏵ Allow" 'face 'agent-ui-action)
                               (lambda () (agent-ui-source--answer canvas id state 'one))
                               "RET: run it, and the same again in this canvas, unasked")
              (agent-ui-button (propertize "⏵ Allow all here" 'face 'agent-ui-action)
                               (lambda () (agent-ui-source--answer canvas id state 'all))
                               "RET: run it, and every source the agent gives this canvas, unasked")
              (agent-ui-button (propertize "⏵ Deny" 'face 'agent-ui-action)
                               (lambda () (agent-ui-source--answer canvas id state nil))
                               "RET: don't run it (the agent sees it in its source's error)"))
        width)))))

(defun agent-ui-source--answer (canvas id state answer)
  "The user's ANSWER to component ID's source STATE waiting in CANVAS.
ANSWER: `one' (this command or file, remembered for CANVAS), `all' (every
source of CANVAS), nil (not run, said in its error).  Allowed: it starts,
and so do the others waiting that the yes covers."
  (when (buffer-live-p canvas)
    (with-current-buffer canvas
      (when (and (eq (agent-ui-source--state canvas id) state) (agent-ui-source--state-waiting state))
        (setf (agent-ui-source--state-waiting state) nil)
        (if (null answer)
            (progn
              (setf (agent-ui-source--state-error state) "source: not run: the user didn't let it")
              (agent-ui--dirty (list id)))
          (push (if (eq answer 'all) t (agent-ui-source--asked state)) agent-ui-source--allowed)
          (maphash (lambda (key other)
                     (when (and (agent-ui-source--state-waiting other)
                                (or (eq answer 'all)
                                    (equal (agent-ui-source--asked other) (agent-ui-source--asked state))))
                       (setf (agent-ui-source--state-waiting other) nil)
                       (agent-ui-source--begin canvas key other)
                       (agent-ui--dirty (list key))))
                   agent-ui-source--states)
          (agent-ui-source--begin canvas id state)
          (agent-ui--dirty (list id)))))))


(cl-defun agent-ui-source-status (id &key canvas)
  "Return component ID's source in CANVAS as it goes, a plist for the agent.
:kind, :running, :paused (a poll or file while its canvas is hidden),
:exit, :lines (how many), :log, :error; nil if it has none."
  (when (agent-ui--live-canvas-p canvas)
    (when-let* ((target (agent-ui--target canvas))
                (state (agent-ui-source--state (car target) (agent-ui--key id (nth 1 target)))))
      (append
       (list :kind (symbol-name (agent-ui-source--state-kind state))
             ;; A command until its end is handled (its last lines, exit code
             ;; and patch: `agent-ui-source--exited' clears its process), not
             ;; only until it's dead: its sentinel runs a moment after.
             :running (if (or (timerp (agent-ui-source--state-timer state))
                              (if (eq (agent-ui-source--state-kind state) 'command)
                                  (agent-ui-source--state-process state)
                                (process-live-p (agent-ui-source--state-process state))))
                          t :false)
             :lines (agent-ui-source--state-count state))
       (when (agent-ui-source--state-waiting state) (list :waiting t))
       (when (and (timerp (agent-ui-source--state-timer state)) (agent-ui-source--hidden-p (car target)))
         (list :paused t))
       (when (agent-ui-source--state-exit state) (list :exit (agent-ui-source--state-exit state)))
       (when (agent-ui-source--state-log state) (list :log (agent-ui-source--state-log state)))
       (when (agent-ui-source--state-error state) (list :error (agent-ui-source--state-error state)))))))


(provide 'agent-ui-source)

;;; agent-ui-source.el ends here
