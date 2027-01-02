;;; agent-ui-core.el --- Component types: the registry, checking and drawing  -*- lexical-binding: t; -*-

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

;; Agent UI's component types: the registry, `agent-ui-define', checking an
;; component's properties, drawing it with its errors contained.
;;
;; A component is a plist, as `json-parse-string' makes it from the agent's JSON
;; (`agent-ui-parse-json'): (:id "build" :type "progress" :value 3 :max 12).
;; Its type, defined once with `agent-ui-define', lists its properties and
;; draws it as text (and, optionally, for the GUI).

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(autoload 'decoded-time-set-defaults "time-date")
(autoload 'parse-time-string "parse-time")
(autoload 'color-name-to-rgb "color")
(autoload 'color-rgb-to-hex "color")
(autoload 'svg-circle "svg")
(autoload 'svg-create "svg")
(autoload 'svg-print "svg")
(autoload 'svg-node "svg")
(autoload 'svg-rectangle "svg")
(autoload 'svg-text "svg")

;; ====== VARIABLES ======

(defconst agent-ui-directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Where Agent UI is installed: its Lisp, bin/, skills/ and assets/.")

(defgroup agent-ui nil
  "What a coding agent shows the user in Emacs."
  :group 'tools
  :prefix "agent-ui-")

(defcustom agent-ui-max-chars 20000
  "Maximum number of characters a component's drawing may have.

The most characters a component's drawing may have; the rest is left out,
with a line saying so."
  :type 'natnum)

(defcustom agent-ui-max-rows 500
  "The most rows (a table's, a heatmap's) or values (a chart's) a component draws."
  :type 'natnum)

(defcustom agent-ui-max-cell-lines 20
  "Maximum number of lines a cell, or a log, code or diff line, wraps onto.

The most lines a table's cell, or a line of a log, code or a diff, is
wrapped onto; past them, its last line ends with …"
  :type 'natnum)

(defface agent-ui-title '((t :inherit bold))
  "A component's title, the line (or lines) above it.")

(defface agent-ui-error '((t :inherit error))
  "A component that couldn't be drawn: the error in its place.")

(defface agent-ui-muted '((t :inherit shadow))
  "Secondary text: what was left out, a hint.")

(defface agent-ui-success '((t :inherit success))
  "What went well: a step done, a test passed.")

(defface agent-ui-warning '((t :inherit warning))
  "What needs a look.")

(define-error 'agent-ui-error "Agent UI")

(defconst agent-ui--reserved '(:id :type :title :caption :source :actions :close :with)
  "Keys every component may have, whatever its type.

Keys every component may have; no type's property is named so.  :caption,
a muted line above it (under its title), as a log's counts line.  :close only
on a type that finishes (its :finished); :with, the id of the question it's
shown with (it goes when that's answered: agent-ui-agent.el).")

(defvar agent-ui-file-directory nil
  "Directory a `file' property's relative name is in.

The directory a `file' property's relative name is in (nil: the current
buffer's): while a request is answered, the agent's.")

(defcustom agent-ui-staging-directory (locate-user-emacs-file "agent-ui/staged/")
  "Where the types the agent made wait for the user's review.
Here, not in agent-ui-staging.el: `agent-ui-mode' looks in it without
loading that (agent-ui.el)."
  :type 'directory :group 'agent-ui)

(defcustom agent-ui-kept-directory (locate-user-emacs-file "agent-ui/kept/")
  "Where the types the user kept are.
Loaded at each start (`agent-ui-load-kept'), when there are any."
  :type 'directory :group 'agent-ui)

(defun agent-ui--type-files (directory)
  "The type files in DIRECTORY (NAME.el), nil if none or no DIRECTORY."
  (and (file-directory-p directory)
       (directory-files directory t "\\`[a-z][a-z0-9-]*\\.el\\'")))

(defconst agent-ui--kinds '(string number integer boolean list any file)
  "The kinds of property, with (choice SYMBOL...).")

(cl-defstruct (agent-ui-prop (:constructor agent-ui--make-prop))
  "A property of a component type."
  key kind doc default required)

(cl-defstruct (agent-ui-type (:constructor agent-ui--make-type))
  "A component type (see `agent-ui-define')."
  name doc props example animated text gui append check prepare extend file finished whole framed)

(defvar agent-ui--from-agent nil
  "Non-nil while the agent's request is answered (bin/agent-ui, the MCP tools).
What it asks Emacs to run or read for it waits for the user's yes
\(`agent-ui-source-allow'); Lisp's own calls don't (agent-ui-request.el
binds it).")

(defvar agent-ui--defining nil
  "The type being defined, while its example is checked (`agent-ui--register').")

(defvar agent-ui--types (make-hash-table :test #'eq)
  "The component types, by name (a symbol).")

(defvar agent-ui--type-features nil
  "The component types defined by loading a feature: (NAME . FEATURE)...
FEATURE is required the first time NAME is looked up, if it isn't loaded
yet (`agent-ui-autoload-type').")

;; ====== ERRORS ======

(defun agent-ui--fail (format-string &rest args)
  "Signal `agent-ui-error' with a message: FORMAT-STRING with ARGS."
  (signal 'agent-ui-error (list (apply #'format format-string args))))

(defun agent-ui-error-message (err)
  "Return the message of ERR, a signal's data.

The message of ERR, a signal's data: its own text for `agent-ui-error'
\(not prefixed with \"Agent UI\")."
  (if (eq (car err) 'agent-ui-error)
      (cadr err)
    (error-message-string err)))

(defun agent-ui-time-seconds (string)
  "Return STRING, a date and time, as epoch seconds (a float); nil if it isn't.

STRING is ISO 8601's (2026-11-10T18:30:00Z, its fraction of a second
kept) or RFC 822's, as `parse-time-string' reads them.  A date alone is
its midnight; without a zone, local time.  Its date checked first, never
encoded without one: `encode-time' signals on what's missing."
  (let ((time (parse-time-string string t)))
    (when (and (decoded-time-year time) (decoded-time-month time) (decoded-time-day time))
      (float-time (encode-time (decoded-time-set-defaults time))))))

;; ====== DEFINING A TYPE ======

(defun agent-ui--kind-p (kind)
  "Return non-nil if KIND is a kind of property (see `agent-ui--kinds')."
  (or (memq kind agent-ui--kinds)
      (and (eq (car-safe kind) 'choice)
           (cdr kind)
           (cl-every #'symbolp (cdr kind)))))

(defun agent-ui--kind-name (kind)
  "KIND as the catalog says it: \"number\", \"one of: a, b\"."
  (if (eq (car-safe kind) 'choice)
      (concat "one of: " (mapconcat #'symbol-name (cdr kind) ", "))
    (symbol-name kind)))

(defun agent-ui--parse-prop (type entry)
  "Parse ENTRY of TYPE's :props into an `agent-ui-prop'.

ENTRY of TYPE's :props, (NAME KIND DOC [:default VALUE] [:required BOOL]),
as an `agent-ui-prop'."
  (pcase entry
    (`(,(and name (pred symbolp)) ,kind ,(and doc (pred stringp)) . ,keys)
     (let ((key (intern (concat ":" (symbol-name name)))))
       (when (memq key agent-ui--reserved)
         (agent-ui--fail "%s: no property may be named %s (every component has it)" type name))
       (unless (agent-ui--kind-p kind)
         (agent-ui--fail "%s: property %s's kind %S isn't one of %s, (choice ...)"
                         type name kind (mapconcat #'symbol-name agent-ui--kinds ", ")))
       (cl-loop for (k _) on keys by #'cddr
                unless (memq k '(:default :required))
                do (agent-ui--fail "%s: property %s has %S: only :default and :required" type name k))
       (let ((prop (agent-ui--make-prop :key key :kind kind :doc doc
                                        :required (plist-get keys :required))))
         (when-let* ((default (plist-get keys :default)))
           (setf (agent-ui-prop-default prop)
                 ;; A file property's :here: the agent's directory (see
                 ;; `agent-ui-file-directory'), when the component is shown.
                 (if (and (eq default :here) (eq kind 'file))
                     :here
                   (agent-ui--check-value type prop default))))
         prop)))
    (_ (agent-ui--fail "%s: %S isn't a property: (NAME KIND DOC [:default VALUE] [:required t])"
                       type entry))))

(cl-defun agent-ui--register (name doc &key props example animated text gui append check prepare extend finished
                                   whole framed file)
  "Define the component type NAME with documentation DOC.

See `agent-ui-define'; replaces one so named.  The keys PROPS, EXAMPLE,
ANIMATED, TEXT, GUI, APPEND, CHECK, PREPARE, EXTEND, FINISHED, WHOLE,
FRAMED and FILE are those of `agent-ui-define'."
  (unless (and (symbolp name) (string-match-p "\\`[a-z][a-z0-9-]*\\'" (symbol-name name)))
    (agent-ui--fail "%S: a type's name is a symbol of a-z, 0-9 and -" name))
  (unless (stringp doc)
    (agent-ui--fail "%s: no documentation string" name))
  (unless (functionp text)
    (agent-ui--fail "%s: no :text function drawing it" name))
  (dolist (fn (list gui append check prepare extend finished framed (and (not (eq animated t)) animated)))
    (when (and fn (not (functionp fn)))
      (agent-ui--fail "%s: %S isn't a function" name fn)))
  (let* ((props (mapcar (lambda (entry) (agent-ui--parse-prop name entry)) props))
         (keys (mapcar #'agent-ui-prop-key props))
         (type (agent-ui--make-type :name name :doc doc :props props :example example
                                    :animated animated :text text :gui gui
                                    :append append :check check :prepare prepare :extend extend
                                    :finished finished :whole whole :framed framed
                                    :file file)))
    (when (/= (length keys) (length (delete-dups (copy-sequence keys))))
      (agent-ui--fail "%s: a property is named twice" name))
    ;; Its example must be right: the agent copies it.  The type given as
    ;; itself, not defined yet (`agent-ui-type' takes it).
    (when example
      (let ((agent-ui--defining type))
        (agent-ui-check type example)))
    (puthash name type agent-ui--types)
    name))

(defmacro agent-ui-define (name doc &rest args)
  "Define NAME, a component type, documented by DOC (the agent reads it).

ARGS are keywords:
  :props    its properties, each (NAME KIND DOC [:default VALUE]
            [:required t]).  KIND: string, number, integer, boolean, list,
            any, file (a name, relative to the agent's directory), or
            (choice SYMBOL...) (JSON's strings become the symbol).  A file
            property's :default :here is the agent's directory.
  :example  a component of it, a plist (:value 3 :max 12): checked, shown in
            the catalog.
  :text     (lambda (PROPS CTX) ...) drawing it as text: a string, maybe
            propertized.  PROPS: its properties checked, defaults filled
            (`agent-ui-check'); CTX: `agent-ui-context'.
  :gui      the same, for a graphic frame (optional: else :text).
  :animated t, or (lambda (PROPS) ...) saying whether these are: redrawn as
            time passes, CTX's :tick counting.  It may return a number:
            the seconds until their drawing changes (a time shown to the
            second: `agent-ui-format-duration-wait'), not drawn again
            before then.
  :append   (lambda (COMPONENT PATCH) ...) returning COMPONENT with PATCH's
            lists added (optional: else they're appended, `agent-ui-append-to').
  :check    (lambda (PROPS) ...) checking more than each property's kind
            (a list's items, properties that go together): returns PROPS,
            maybe normalized, or signals `agent-ui-error' (`agent-ui--fail').
            What it returns is drawn; what's kept is the component as given.
  :prepare  (lambda (COMPONENT) ...) returning COMPONENT as it's kept, once
            checked, each time it's shown or changed: for what it notes as
            time passes (a step's start).  Called again on what it returned:
            a second call changes nothing.
  :extend   (lambda (OLD NEW CTX) ...) when it was drawn as OLD and is now
            NEW (lines appended to it, say), both checked: the edits making
            OLD's drawing NEW's, or nil to draw it again (optional: else it's
            drawn again).  Edits, a list done in order on its drawing's lines
            (from 0): (replace LINE TEXT), (delete LINE COUNT), (insert
            BEFORE-END TEXT), TEXT lines put before its last BEFORE-END lines
            (0: at its end).  For drawing only what's appended to a long one.
  :finished (lambda (PROPS) ...) whether it finished: `done' (all of it
            went well), `failed' (some of it didn't), nil (not yet).  A type
            that finishes takes :close, and closes itself once done (see
            agent-ui-finished.el).
  :whole    t: its drawing isn't cut at `agent-ui-max-chars' as a whole
            (each component it draws in it is: a panel's children); it keeps
            its own size in bounds (a panel cuts its lines inside its frame).
  :framed   (lambda (COMPONENT CTX) ...) whether COMPONENT (as given, not
            checked) draws its title in its frame (a panel's top border),
            not over it: its title then CTX's :border-title, for :text and
            :gui to draw (cut to fit), its caption still over it (optional:
            else its title is over it).

Defining a type again replaces it."
  (declare (indent defun) (doc-string 2))
  (let ((unknown (cl-loop for (k _) on args by #'cddr
                          unless (memq k '(:props :example :text :gui :animated :append :check :prepare :extend
                                               :finished :whole :framed))
                          collect k)))
    (when unknown
      (error "Agent UI: agent-ui-define %s: unknown keys %S" name unknown)))
  `(agent-ui--register ',name ,doc
                       :props ',(plist-get args :props)
                       :example ',(plist-get args :example)
                       :animated ,(plist-get args :animated)
                       :text ,(plist-get args :text)
                       :gui ,(plist-get args :gui)
                       :append ,(plist-get args :append)
                       :check ,(plist-get args :check)
                       :prepare ,(plist-get args :prepare)
                       :extend ,(plist-get args :extend)
                       :finished ,(plist-get args :finished)
                       :whole ,(plist-get args :whole)
                       :framed ,(plist-get args :framed)
                       :file (or load-file-name buffer-file-name)))

(defun agent-ui-autoload-type (name feature)
  "Have the component type NAME defined by requiring FEATURE when it's needed.

Its file is loaded the first time NAME is looked up (`agent-ui-type': a
component of it shown, checked, drawn), not before: Agent UI's own types
are, each its file, so that Emacs's start doesn't wait for 30 of them.
`agent-ui-types' names it meanwhile.  Returns NAME."
  (setf (alist-get name agent-ui--type-features) feature)
  name)

(defun agent-ui--require (feature)
  "Load FEATURE (an Agent UI file's) if it isn't, from Agent UI's folder first.
In a long `load-path' (265 folders, Agent UI's the 195th), finding a file
took ~2 ms, as long as loading a small one."
  (unless (featurep feature)
    (let ((load-path (cons agent-ui-directory load-path)))
      (require feature))))

(defun agent-ui--type-get (name)
  "Return the component type NAME (a symbol), nil if there's none.
Its file is loaded first if it's one of `agent-ui--type-features' not
loaded yet."
  (or (gethash name agent-ui--types)
      (when-let* ((feature (alist-get name agent-ui--type-features))
                  ((not (featurep feature))))
        (agent-ui--require feature)
        (gethash name agent-ui--types))))

(defun agent-ui-load-types ()
  "Load the files of the component types not loaded yet (`agent-ui-autoload-type')."
  (pcase-dolist (`(,_ . ,feature) agent-ui--type-features)
    (agent-ui--require feature)))

(defun agent-ui-undefine (name)
  "Forget the component type NAME."
  (setq agent-ui--type-features (assq-delete-all name agent-ui--type-features))
  (remhash name agent-ui--types))

(defun agent-ui-types ()
  "The component types' names, sorted, those whose file isn't loaded yet too."
  (sort (delete-dups
         (append (hash-table-keys agent-ui--types)
                 (cl-loop for (name . feature) in agent-ui--type-features
                          unless (featurep feature) collect name)))
        (lambda (a b) (string< (symbol-name a) (symbol-name b)))))

(declare-function project-root "project")

(defvar agent-ui--session-buffer)
(declare-function agent-ui--session-cwd "agent-ui-agent" (buffer))
(declare-function agent-ui--canvas-session "agent-ui-agent" (name))

(defun agent-ui--agent-project (&optional canvas)
  "The root of the agent's project, its true name, a folder name; or nil.
What Emacs reads for the agent unasked lies in it: a file source's file,
a component's file whose drawing it's given back.  The project of the
working directory of CANVAS's session (a canvas buffer or its name;
default: the current buffer): agent-shell's, never a directory the agent
gives (the canvas's was where its request came from: `cd /' made all of
/ its project).  Nil, no project: no session, or one whose project root
is the home directory, / or above the home directory (all of ~ isn't a
project)."
  (let* ((buffer (cond ((bufferp canvas) canvas)
                       ((null canvas) (current-buffer))))
         (session (cond ((and (buffer-live-p buffer) (local-variable-p 'agent-ui--session-buffer buffer))
                         (buffer-local-value 'agent-ui--session-buffer buffer))
                        ((and (stringp canvas) (fboundp 'agent-ui--canvas-session))
                         (car (agent-ui--canvas-session canvas))))))
    (when (and (buffer-live-p session) (fboundp 'agent-ui--session-cwd))
      (let* ((dir (agent-ui--session-cwd session))
             (root (file-name-as-directory
                    (file-truename (or (when-let* (((fboundp 'project-current))
                                                   (project (project-current nil dir)))
                                         (project-root project))
                                       dir)))))
        (unless (file-in-directory-p (expand-file-name "~") root)
          root)))))

(defun agent-ui--files-outside (component root)
  "The files COMPONENT and its children read that are outside ROOT.
Their file properties' values (code's, html's, image's); a folder one
\(its default the agent's directory: files', diff's) isn't read.  ROOT
nil (no project): all of them."
  (let ((found nil))
    (cl-labels ((walk (c)
                  (when (agent-ui--plist-p c)
                    (when-let* ((type (ignore-error agent-ui-error (agent-ui-type (plist-get c :type)))))
                      (dolist (prop (agent-ui-type-props type))
                        (let ((value (plist-get c (agent-ui-prop-key prop))))
                          (when (and (eq (agent-ui-prop-kind prop) 'file)
                                     (not (eq (agent-ui-prop-default prop) :here))
                                     (stringp value) (not (string-empty-p value))
                                     (not (and root (file-in-directory-p (expand-file-name value agent-ui-file-directory)
                                                                         root))))
                            (push value found)))))
                    (let ((children (plist-get c :children)))
                      (mapc #'walk (if (vectorp children) (append children nil) children))))))
      (walk component))
    (nreverse found)))

(defun agent-ui--keep-files-in (component what canvas)
  "Signal an error for WHAT if COMPONENT reads a file outside the project.
WHAT gives COMPONENT's drawing back to the agent; its project is CANVAS's
session's (`agent-ui--agent-project').  Emacs isn't in the agent's
sandbox: {\"type\": \"code\", \"file\": \"~/.ssh/id_rsa\"} rendered
gave it the key.  Only the agent's request (`agent-ui--from-agent');
drawn for the user, wherever it is."
  (when agent-ui--from-agent
    (let ((root (agent-ui--agent-project canvas)))
      (when-let* ((files (agent-ui--files-outside component root)))
        (agent-ui--fail "%s: %s is outside your project (%s): its text isn't given back to you (Emacs isn't in your sandbox); shown, it's drawn for the user"
                        what (car files)
                        (if root (abbreviate-file-name (directory-file-name root))
                          "none: no agent-shell session, or it works in your home folder"))))))

(defun agent-ui-type (type)
  "The component type TYPE: an `agent-ui-type', its name (a symbol or a string).
Its file is loaded first if it isn't yet (`agent-ui-autoload-type').  An
`agent-ui-type' only the one defined by its name: one made elsewhere (a
dashboard's :ui read, #s(agent-ui-type ...)) brought functions of its
own, run as it was checked and drawn.  Signals `agent-ui-error' if
there's none."
  (cond
   ((agent-ui-type-p type)
    (if (or (eq type (gethash (agent-ui-type-name type) agent-ui--types))
            (eq type agent-ui--defining))
        type
      (agent-ui--fail "a type is given by its name (\"text\", \"table\"...), not as a record")))
   ((and (or (symbolp type) (stringp type)) type
         (agent-ui--type-get (if (stringp type) (intern type) type))))
   ((null type)
    (agent-ui--fail "no type given; types: %s"
                    (mapconcat #'symbol-name (agent-ui-types) ", ")))
   (t
    (agent-ui--fail "unknown type %s; types: %s"
                    (agent-ui--show-value type)
                    (mapconcat #'symbol-name (agent-ui-types) ", ")))))

;; ====== CHECKING AN COMPONENT ======

(defun agent-ui--show-value (value)
  "VALUE as JSON would write it, about, for an error."
  (pcase value
    ('nil "null")
    ('t "true")
    (:false "false")
    ((pred stringp) (format "%S" (truncate-string-to-width value 40 nil nil "…")))
    ((pred symbolp) (format "%S" (symbol-name value)))
    (_ (truncate-string-to-width (format "%S" value) 40 nil nil "…"))))

(defmacro agent-ui-with-file-as-on-disk (&rest body)
  "BODY with files read as they are on disk, through no file handler.
A component's file is the agent's: no handler of Emacs's runs on it (a
.gpg decrypted, pinentry asked; a compressed one's tool), its bytes
read as they are."
  (declare (indent 0) (debug t))
  `(let ((file-name-handler-alist nil))
     ,@body))

(defun agent-ui--check-value (type prop value)
  "Check VALUE of PROP, a property of TYPE.

VALUE of PROP, a property of TYPE (its name), as the type gets it; signals
`agent-ui-error' if it isn't of PROP's kind."
  (let ((kind (agent-ui-prop-kind prop)))
    (cl-flet ((bad ()
                (agent-ui--fail "%s: %s must be %s, not %s"
                                type (substring (symbol-name (agent-ui-prop-key prop)) 1)
                                (pcase kind
                                  ('integer "an integer") ('any "anything") ('list "a list")
                                  ('file "a file's name")
                                  ((pred symbolp) (concat "a " (symbol-name kind)))
                                  (_ (agent-ui--kind-name kind)))
                                (agent-ui--show-value value))))
      (pcase kind
        ('string (if (stringp value) value (bad)))
        ;; Absolute: relative to the agent's directory.  A local one: a
        ;; remote one's read would connect (TRAMP: ssh, sudo) from a drawing.
        ('file (cond ((not (and (stringp value) (not (string-empty-p value)))) (bad))
                     ((file-remote-p value)
                      (agent-ui--fail "%s: %s must be a local file, not a remote one: %s"
                                      type (substring (symbol-name (agent-ui-prop-key prop)) 1)
                                      (agent-ui--show-value value)))
                     (t (expand-file-name value agent-ui-file-directory))))
        ('number (if (numberp value) value (bad)))
        ('integer (if (integerp value) value (bad)))
        ('boolean (pcase value ('t t) ((or :false 'nil) nil) (_ (bad))))
        ;; Inside them, false stays :false (a table's cell shows it).
        ;; A proper list: an append of a number made one dotted.
        ('list (if (proper-list-p value) value (bad)))
        ('any value)
        (`(choice . ,choices)
         (let ((sym (cond ((stringp value) (intern-soft value))
                          ((symbolp value) value))))
           (if (and sym (memq sym choices)) sym (bad))))))))

(defvar agent-ui--memo nil
  "The drawings an animation's frame reuses: a hash table, or nil.
Bound by a canvas while it draws a frame of an animated component, to
the drawings of its parts kept from its earlier frames (`agent-ui-memo').")

(defvar agent-ui--memo-before nil
  "While a component that changed is drawn again: its last drawing's memo.
`agent-ui--memo' is then a new one: what's drawn the same as last time
\(a panel's children that didn't change, their checks) is taken from this
one into it (`agent-ui--memo-get'), the rest drawn anew; what isn't taken
goes with this one.")

(defun agent-ui--memo-get (key default)
  "KEY's value in `agent-ui--memo', else DEFAULT.
Not there, but in `agent-ui--memo-before': taken from there into it."
  (let ((kept (gethash key agent-ui--memo default)))
    (if (and (eq kept default) agent-ui--memo-before)
        (let ((before (gethash key agent-ui--memo-before default)))
          (unless (eq before default)
            (puthash key before agent-ui--memo))
          before)
      kept)))

(defun agent-ui-check (type component)
  "Check and complete the properties of COMPONENT.

The properties of COMPONENT (a plist), of TYPE (a type or its name): checked,
each of TYPE's there, its default if COMPONENT doesn't give it.  Signals
`agent-ui-error' for a property TYPE doesn't have, one of the wrong kind, a
required one missing, or what the type's :check refuses.  COMPONENT's :id,
:type and :title are left out.
In an animation's frames (`agent-ui--memo'), the same component checked
once: what its first frame's check returned, a copy (a frame checked it
twice, whether it's animated and as it's drawn; a panel each child, again)."
  (if-let* ((memo agent-ui--memo)
            ((consp component))
            (of (agent-ui-type type))
            ;; What it's checked against: its type, the folder its files
            ;; are relative to (a file kind, :here).
            (key (list :checked of component agent-ui-file-directory default-directory)))
      (let ((kept (agent-ui--memo-get key memo)))
        ;; A type of no properties checks to nil: kept too.
        (copy-sequence (if (eq kept memo)
                           (puthash key (agent-ui--check of component) memo)
                         kept)))
    (agent-ui--check type component)))

(defun agent-ui--check (type component)
  "Check and complete the properties of COMPONENT, of TYPE (`agent-ui-check')."
  (let* ((type (agent-ui-type type))
         (name (agent-ui-type-name type))
         (props (agent-ui-type-props type))
         (result nil))
    (unless (and (listp component) (cl-evenp (length component)))
      (agent-ui--fail "%s: a component is an object of properties, not %s"
                      name (agent-ui--show-value component)))
    (cl-loop for (key _) on component by #'cddr
             unless (or (memq key agent-ui--reserved)
                        (cl-find key props :key #'agent-ui-prop-key))
             do (agent-ui--fail "%s: unknown property %s; its properties: %s"
                                name (agent-ui--show-value
                                      (if (keywordp key) (substring (symbol-name key) 1) key))
                                (if props
                                    (mapconcat (lambda (p) (substring (symbol-name (agent-ui-prop-key p)) 1))
                                               props ", ")
                                  "none")))
    (dolist (prop props)
      (let* ((key (agent-ui-prop-key prop))
             (value (plist-get component key)))
        (setq result
              (plist-put result key
                         (cond
                          (value (agent-ui--check-value name prop value))
                          ((agent-ui-prop-required prop)
                           (agent-ui--fail "%s: %s is required"
                                           name (substring (symbol-name key) 1)))
                          ((eq (agent-ui-prop-default prop) :here)
                           (file-name-as-directory (expand-file-name (or agent-ui-file-directory default-directory))))
                          (t (agent-ui-prop-default prop)))))))
    (if-let* ((check (agent-ui-type-check type)))
        (funcall check result)
      result)))

;; ====== CHANGING AN COMPONENT ======

(defun agent-ui--plist-delete (plist key)
  "Return PLIST without the property KEY."
  (cl-loop for (k v) on plist by #'cddr
           unless (eq k key) nconc (list k v)))

(defun agent-ui--same-type-p (a b)
  "Return non-nil if A and B name the same type."
  (equal (format "%s" a) (format "%s" b)))

(defun agent-ui-merge (component patch)
  "Merge PATCH into COMPONENT.

COMPONENT with PATCH's properties: each replaces COMPONENT's, and one PATCH
gives as nil (JSON's null) goes back to its default.  A new COMPONENT; checked
when it's drawn.  Signals `agent-ui-error' if PATCH changes the type."
  (let ((result (copy-sequence component)))
    (cl-loop for (key value) on patch by #'cddr
             do (cond
                 ((eq key :id))
                 ((eq key :source)
                  (agent-ui--fail "an update can't change a source: show the component again"))
                 ((eq key :type)
                  (unless (agent-ui--same-type-p value (plist-get component :type))
                    (agent-ui--fail "an update can't change the type (%s to %s): show it again"
                                    (plist-get component :type) value)))
                 ((null value) (setq result (agent-ui--plist-delete result key)))
                 (t (setq result (plist-put result key value)))))
    result))

(defun agent-ui-append-to (component patch)
  "Append PATCH's lists to COMPONENT's.

COMPONENT with PATCH's lists added to its own: its type's :append, else
each list after COMPONENT's (its default's, if it has none).  Signals
`agent-ui-error' for a property that isn't a list."
  (let ((type (agent-ui-type (plist-get component :type))))
    (if-let* ((fn (agent-ui-type-append type)))
        (funcall fn component patch)
      (let ((result (copy-sequence component)))
        (cl-loop for (key value) on patch by #'cddr
                 unless (eq key :id)
                 do (let ((prop (cl-find key (agent-ui-type-props type) :key #'agent-ui-prop-key)))
                      (unless (and prop (eq (agent-ui-prop-kind prop) 'list) (listp value))
                        (agent-ui--fail "%s: only lists can be appended to (%s)"
                                        (agent-ui-type-name type)
                                        (string-join
                                         (delq nil (mapcar (lambda (p)
                                                             (when (eq (agent-ui-prop-kind p) 'list)
                                                               (substring (symbol-name (agent-ui-prop-key p)) 1)))
                                                           (agent-ui-type-props type)))
                                         ", ")))
                      (setq result
                            (plist-put result key
                                       (append (if (plist-member component key)
                                                   (plist-get component key)
                                                 (agent-ui-prop-default prop))
                                               value)))))
        result))))

;; ====== DRAWING AN COMPONENT ======

(defun agent-ui-window-columns (window)
  "Return the columns a component drawn for WINDOW may take.

The columns a component drawn for WINDOW may take: all its lines hold in a
graphic frame (a line that wide fits, a cut's arrow in the fringe only past
it: a column left empty made the right side twice the left), one fewer in
a terminal (a line as wide as the window ends in its cut's $)."
  (- (window-max-chars-per-line window) (if (display-graphic-p (window-frame window)) 0 1)))

(cl-defun agent-ui-context (&key (width 80) graphic (tick 0) (char-width 8) (line-height 16) font-size font-ascent
                                 colors id still)
  "Return the context a component's drawing knows of where it's drawn.

What a component's drawing knows of where it's drawn: WIDTH in characters,
GRAPHIC (a graphic frame, else a terminal), TICK (counts up, for
animations), and in a graphic frame a character's CHAR-WIDTH and a line's
LINE-HEIGHT in pixels (for images sized to the text), the text's
FONT-SIZE and FONT-ASCENT in pixels if known (an image drawing a character
as the text does).  COLORS: how many colours its frame shows, if known (a
terminal's 8, 256...; nil: as many as needed).  STILL: a still picture of
it (a snapshot), where buttons would do nothing: none drawn.  ID is the
component's id, in a canvas: its buttons may change it."
  (append (list :width width :graphic graphic :tick tick
                :char-width char-width :line-height line-height)
          (when (and font-size font-ascent) (list :font-size font-size :font-ascent font-ascent))
          (when colors (list :colors colors))
          ;; The component's id, in a canvas: its buttons may change it.
          (when id (list :id id))
          (when still (list :still t))))

(defun agent-ui-finished (component)
  "Return whether COMPONENT finished.

Whether COMPONENT finished (its type's :finished): `done', `failed', or nil
\(not yet, wrong, or of a type that doesn't finish)."
  (condition-case nil
      (let* ((type (agent-ui-type (plist-get component :type)))
             (finished (agent-ui-type-finished type)))
        (and finished (funcall finished (agent-ui-check type component))))
    (error nil)))

(defun agent-ui-check-close (close type)
  "Check CLOSE, a component's :close.

CLOSE, a component's :close (seconds after it finished, true, or false),
of TYPE: an error saying what's wrong, else itself."
  (unless (or (memq close '(t :false)) (and (numberp close) (>= close 0)))
    (agent-ui--fail "close: seconds after it finished (10), true, or false to keep it; not %s"
                    (agent-ui--show-value close)))
  (unless (agent-ui-type-finished (agent-ui-type type))
    (agent-ui--fail "close: a %s doesn't finish (steps, todo and progress do)"
                    (agent-ui-type-name (agent-ui-type type))))
  close)

(defun agent-ui-animated-p (component)
  "Whether COMPONENT is redrawn as time passes (its type's :animated)."
  (and (agent-ui-animated-wait component) t))

(defun agent-ui-animated-wait (component)
  "Seconds COMPONENT's drawing stays as it is as time passes, or nil.
As its type's :animated says: 0 when it changes every frame (a spinner,
:animated t); a number, how long until it changes (a countdown at 8.2 s
showing 8s: 0.3); nil when it isn't animated, or isn't right."
  (condition-case nil
      (let* ((type (agent-ui-type (plist-get component :type)))
             (animated (agent-ui-type-animated type))
             (wait (if (functionp animated)
                       (funcall animated (agent-ui-check type component))
                     animated)))
        (cond ((numberp wait) (max 0 wait))
              (wait 0)))
    (error nil)))

(defun agent-ui-memo (key ctx draw &optional version)
  "Return what DRAW, called with no arguments, draws of KEY in CTX.
For a part of a component drawn the same as time passes (a panel's child
not animated, a step's body): an animation's frames draw it once, then
reuse it (`agent-ui--memo'; by KEY and CTX, its :tick aside), not each
frame (a table, code, Markdown drawn anew every 0.15 s); the component
drawn again as it changed, as its last drawing drew it, if KEY and CTX are
the same (`agent-ui--memo-before': a panel's children that didn't
change).  Drawn anew outside a canvas's drawing.  VERSION: what else
its drawing depends on (a countdown's time as shown): drawn anew when it
changes, only the last one's drawing kept."
  (if (not agent-ui--memo)
      (funcall draw)
    (let* ((key (cons key (cl-loop for (k v) on ctx by #'cddr
                                   unless (eq k :tick) append (list k v))))
           (kept (agent-ui--memo-get key nil)))
      ;; A copy: what's drawn may be changed by what it's drawn into.
      (copy-sequence (cdr (if (and kept (equal (car kept) version))
                              kept
                            (puthash key (cons version (funcall draw)) agent-ui--memo)))))))

(defun agent-ui--cache (size)
  "A cache of SIZE values at most, the one least lately used dropped.
See `agent-ui--cached'."
  (list size (make-hash-table :test #'equal) nil))

(defun agent-ui--cached (cache key make)
  "KEY's value in CACHE (`agent-ui--cache'); made by MAKE if it isn't there.
MAKE is called with no arguments.  A string value given as a copy, its
text properties too: what's drawn of it doesn't change what's kept."
  (let* ((table (nth 1 cache))
         (value (gethash key table cache)))
    (if (eq value cache)
        (progn
          (setq value (funcall make))
          (puthash key value table)
          (push key (nth 2 cache))
          (when (> (hash-table-count table) (nth 0 cache))
            (remhash (car (last (nth 2 cache))) table)
            (setf (nth 2 cache) (butlast (nth 2 cache)))))
      ;; Used: the newest.
      (setf (nth 2 cache) (cons key (delete key (nth 2 cache)))))
    (if (stringp value) (copy-sequence value) value)))

(defun agent-ui-footer (text)
  "Return TEXT marked as a drawing's footer.
A question's buttons, what it says once answered: the cap
\(`agent-ui-max-chars') keeps a drawing's footer whole,
cutting what's above it: a question cut with the rest couldn't be answered
\(no key answers it)."
  (propertize text 'agent-ui-footer t))

(defun agent-ui--footer-start (text)
  "Where TEXT's footer starts, the start of its line; nil if it has none.
Its footer: its last lines marked by `agent-ui-footer', blanks between."
  (let ((pos (length text)) (start nil))
    (while (and (> pos 0)
                (or (get-text-property (1- pos) 'agent-ui-footer text)
                    (memq (aref text (1- pos)) '(?\n ?\s))))
      (when (get-text-property (1- pos) 'agent-ui-footer text)
        (setq start (1- pos)))
      (cl-decf pos))
    (when start
      (let ((newline (cl-position ?\n text :end start :from-end t)))
        (if newline (1+ newline) 0)))))

(defun agent-ui--cut (text max)
  "TEXT cut at MAX characters with a line saying what was left out.
At the end of the last line that fits (a line longer than it all: in it).
That line is marked, `agent-ui-cut': its drawing isn't all there, so it
can't be edited in its place (`agent-ui--extend')."
  (if (<= (length text) max)
      text
    (let ((end (or (cl-position ?\n text :end (1+ max) :from-end t) max)))
      (concat (substring text 0 end)
              "\n"
              (propertize (format "… %d characters more" (- (length text) end))
                          'face 'agent-ui-muted 'agent-ui-cut t)))))

(defun agent-ui--cap (text)
  "TEXT, cut at `agent-ui-max-chars' with a line saying what was left out.
Its footer (`agent-ui-footer': a question's buttons) kept whole, what's
above it cut."
  (if (<= (length text) agent-ui-max-chars)
      text
    (let* ((start (agent-ui--footer-start text))
           (footer (and start (substring text start)))
           (room (- agent-ui-max-chars (length footer) 1)))
      (if (and footer (> room (/ agent-ui-max-chars 4)))
          (concat (agent-ui--cut (string-trim-right (substring text 0 start) "\n+") room)
                  "\n" footer)
        (agent-ui--cut text agent-ui-max-chars)))))

(defface agent-ui-action '((t :inherit link))
  "A component's action: a button putting text into the session's prompt.")

;; Emacs draws an underline as thick as its font says: under an icon of
;; another font than its label's (⏵ in STIX Two Math, beside JetBrains
;; Mono), it was thinner.
(defface agent-ui-action-icon '((t :inherit agent-ui-action :underline nil))
  "An action's icon, before its label: its colour, not underlined.")

(declare-function agent-ui--act "agent-ui-agent" (prompt submit))

(defvar agent-ui-action-function #'agent-ui--act
  "Function called when an action's button is pressed.

Called with an action's PROMPT and SUBMIT when its button is pressed, in
the buffer of the button (agent-ui-agent.el: into its canvas's
session's prompt).")

(defvar-local agent-ui-actions-held nil
  "Non-nil in a canvas whose buttons' prompts are never sent at once.
There, a button's prompt is put into the session's prompt, for the user
to read and send, whatever its submit says: a project dashboard not
trusted (agent-ui-dashboards.el), its buttons a repository's file's.")

(defvar-local agent-ui-own-handlers nil
  "In a canvas: the handlers only its components can call, or nil.
\(DIRECTORY (NAME . FUNCTION)...): a project dashboard's :handlers
\(agent-ui-dashboards.el), run in its project's root; each found before one
of the same name that `agent-ui-define-handler' defined.")

(declare-function agent-ui-handler-press "agent-ui-handler" (name value))
(declare-function agent-ui-handler-action-help "agent-ui-handler" (action))
(declare-function agent-ui-handler-notices "agent-ui-handler" (component ctx))

(defun agent-ui--handler-name-p (value)
  "Whether VALUE names a handler: text of a-z, 0-9 and -, \"knot-spin\".
Never code: a component's JSON comes from an agent, or a repository."
  (let ((case-fold-search nil))
    (and (stringp value) (string-match-p "\\`[a-z][a-z0-9-]*\\'" value) t)))

(defun agent-ui--component-handlers (component)
  "The handlers COMPONENT names: its own (a slider's), its actions'.
Their names, each once."
  (let ((actions (plist-get component :actions)))
    (delete-dups
     (append (and (equal (format "%s" (plist-get component :type)) "slider")
                  (agent-ui--handler-name-p (plist-get component :handler))
                  (list (plist-get component :handler)))
             (and actions
                  (ignore-error agent-ui-error (agent-ui-check-actions actions))
                  (delq nil (mapcar (lambda (action) (plist-get action :handler)) actions)))))))

(defun agent-ui-action-help (prompt submit help)
  "An action's hover text: what RET does with its PROMPT (sent if SUBMIT).
Its prompt is named, after its own HELP if it has one: the prompt is what
the agent gets, whatever HELP says.  HELP alone in a canvas handling its
buttons itself (`agent-ui-answer-function'), where no prompt goes to an
agent.  In a canvas holding its prompts (`agent-ui-actions-held'), it
says it's put into the prompt."
  (let ((does (format "%s \"%s\"" (if (and submit (not agent-ui-actions-held))
                                       "send"
                                     "put into the prompt")
                      (truncate-string-to-width prompt 60 nil nil "…"))))
    (cond ((and help (bound-and-true-p agent-ui-answer-function)) (concat "RET: " help))
          (help (format "RET: %s: %s" help does))
          (t (concat "RET: " does)))))

(defun agent-ui-check-actions (actions &optional prompts-only)
  "ACTIONS, a component's: an error saying what's wrong, else themselves.
Each puts a prompt into the session's, or calls a handler: one of them.
PROMPTS-ONLY: no handler may be called (a table's row actions)."
  (unless (and (listp actions) (not (agent-ui--plist-p actions)))
    (agent-ui--fail "actions: give an array: [{\"label\": ..., \"prompt\": ...}]"))
  (when (> (length actions) 6)
    (agent-ui--fail "actions: at most 6, not %d" (length actions)))
  (cl-loop for action in actions
           for i from 1
           do (unless (agent-ui--plist-p action)
                (agent-ui--fail "actions: action %d must be {\"label\": ..., \"prompt\": ...}" i))
           (cl-loop for (k _) on action by #'cddr
                    unless (memq k (if prompts-only
                                       '(:label :prompt :submit :help)
                                     '(:label :prompt :submit :help :handler :value)))
                    do (agent-ui--fail (if prompts-only
                                           "actions: action %d has %s: it has label, prompt, submit, help"
                                         "actions: action %d has %s: an action has label, prompt, submit, help, or handler and value")
                                       i (agent-ui--show-value (substring (symbol-name k) 1))))
           (if (plist-member action :handler)
               (progn
                 (dolist (key '(:prompt :submit))
                   (when (plist-member action key)
                     (agent-ui--fail "actions: action %d has both handler and %s: a prompt (maybe with submit), or a handler (maybe with value)"
                                     i (substring (symbol-name key) 1))))
                 (unless (agent-ui--handler-name-p (plist-get action :handler))
                   (agent-ui--fail "actions: action %d's handler is a handler's name (a-z, 0-9 and -), never code, not %s"
                                   i (agent-ui--show-value (plist-get action :handler)))))
             (when (plist-member action :value)
               (agent-ui--fail "actions: action %d has a value without a handler to call with it" i)))
           (dolist (key (if (plist-member action :handler) '(:label :help) '(:label :prompt :help)))
             (let ((value (plist-get action key)))
               (unless (or (and (eq key :help) (null value))
                           (and (stringp value) (not (string-blank-p value))))
                 (agent-ui--fail "actions: action %d's %s must be text" i (substring (symbol-name key) 1)))))
           (unless (memq (plist-get action :submit) '(nil t :false))
             (agent-ui--fail "actions: action %d's submit is true or false" i)))
  actions)

(defun agent-ui--actions (actions width)
  "Draw ACTIONS as a row of buttons.

ACTIONS as a row of buttons, broken to WIDTH (`agent-ui-button-row'); nil
if there are none (or they're wrong).  Hovered, each says what it does
\=(`agent-ui-action-help'): the prompt it puts into the session's prompt,
or sends, after its own :help; or the handler it calls."
  (when (and actions (ignore-error agent-ui-error (agent-ui-check-actions actions)))
    (agent-ui-button-row
     (mapcar
      (lambda (action)
        (let ((prompt (plist-get action :prompt))
              (submit (eq (plist-get action :submit) t))
              (handler (plist-get action :handler))
              (label (agent-ui-button-label (plist-get action :label))))
          (if handler
              (progn
                (agent-ui--require 'agent-ui-handler)
                (agent-ui-button label
                                 (lambda () (agent-ui-handler-press handler (plist-get action :value)))
                                 (agent-ui-handler-action-help action)))
            (agent-ui-button label
                             (lambda () (funcall agent-ui-action-function prompt submit))
                             (agent-ui-action-help prompt submit (plist-get action :help))))))
      actions)
     width)))

(defun agent-ui--border-title (component ctx)
  "Return COMPONENT's title if it's drawn in its frame in CTX, else nil.
Its type's :framed saying so (a panel with a border: its top border, see
`agent-ui-define'), its title some text, not left out (CTX's :untitled):
its newlines spaces.  A :framed failing: its title over it, as any."
  (when-let* (((not (plist-get ctx :untitled)))
              (title (plist-get component :title))
              ((stringp title))
              ((not (string-blank-p title)))
              ;; A type there's none of: drawn as its error, its title as any.
              (framed (ignore-error agent-ui-error
                        (agent-ui-type-framed (agent-ui-type (plist-get component :type)))))
              ;; A :framed of the agent's that fails (a type it made): its
              ;; title over it, said once drawn as any.
              ((condition-case err (funcall framed component ctx)
                 (error (message "Agent UI: %s's :framed failed: %s" (plist-get component :type)
                                 (error-message-string err))
                        nil))))
    (string-trim (replace-regexp-in-string "[\n\r]+" " " title))))

(defun agent-ui--title-text (component ctx)
  "Return COMPONENT's title and caption as drawn in CTX.

COMPONENT's title as drawn above it in CTX, then its caption (a muted line,
as a log's counts: 12 files changed), each with the newline after it; nil
if it has neither (or one that isn't text: the component's error to show;
a blank title is none).
Their newlines spaces; a title too long for the width wrapped (it was one
line cut with …, its rest nowhere; `agent-ui-max-cell-lines' lines at
most), a caption cut with ….  CTX's :untitled: its title left out, its
caption kept (a canvas's lone panel: its bar says it, see
`agent-ui-canvas-title'); drawn in its frame (`agent-ui--border-title'):
the same."
  (let ((title (and (not (plist-get ctx :untitled))
                    (not (agent-ui--border-title component ctx))
                    (plist-get component :title)))
        (caption (plist-get component :caption))
        (width (plist-get ctx :width)))
    (agent-ui--non-empty
     (when (and (stringp title) (not (string-blank-p title)))
       (let ((title (replace-regexp-in-string "[\n\r]+" " " title)))
         (concat (propertize (if (and width (> (string-width title) width))
                                 (string-join (agent-ui-wrap-lines title width) "\n")
                               title)
                             'face 'agent-ui-title)
                 "\n")))
     (when (and (stringp caption) (not (equal caption "")))
       (let ((caption (replace-regexp-in-string "[\n\r]+" " " caption)))
         (concat (propertize (if width (agent-ui-truncate caption width) caption) 'face 'agent-ui-muted)
                 "\n"))))))

(defun agent-ui--non-empty (&rest texts)
  "TEXTS joined; nil if that's empty."
  (let ((text (apply #'concat texts)))
    (and (not (string-empty-p text)) text)))

(defconst agent-ui--answer-row-types '("choice" "compare" "rank")
  "Questions whose actions go beside their Answer button.

The questions whose actions are drawn beside their Answer button, on its
row (see `agent-ui-ask-answer-button'), while they wait for an answer:
one row of buttons, aligned.")

(defun agent-ui--actions-beside-answer-p (component)
  "Return non-nil if COMPONENT's actions go beside its Answer button.

Whether COMPONENT's actions go beside its Answer button (see
`agent-ui--answer-row-types'), not under it."
  (and (member (plist-get component :type) agent-ui--answer-row-types)
       (plist-get component :actions)
       (not (plist-get component :answered))))

(defun agent-ui--actions-text (component ctx)
  "Return COMPONENT's actions as drawn under it in CTX.

COMPONENT's actions as drawn under it in CTX, the newline before them; nil
if it has none, in a still picture (CTX's :still), or beside its Answer
\(`agent-ui--actions-beside-answer-p')."
  (when-let* (((not (plist-get ctx :still)))
              ((not (agent-ui--actions-beside-answer-p component)))
              (buttons (agent-ui--actions (plist-get component :actions) (plist-get ctx :width))))
    (concat "\n" buttons)))

(defun agent-ui--under-text (component ctx)
  "Return what's drawn under COMPONENT in CTX: its actions, its notices.
Its handlers' notices (`agent-ui-handler-notices') in a still picture too:
it says what's wrong there as well.  The newline before them; nil if none."
  (agent-ui--non-empty
   (agent-ui--actions-text component ctx)
   (when (agent-ui--component-handlers component)
     (agent-ui--require 'agent-ui-handler)
     (when-let* ((notices (agent-ui-handler-notices component ctx)))
       (concat "\n" notices)))))

(defun agent-ui-render (component ctx)
  "Draw COMPONENT as text in CTX.

COMPONENT drawn as text, its title above (`agent-ui--title-text') or in
its frame (`agent-ui--border-title': CTX's :border-title), its actions
\(and what's wrong with its handlers) under it: by its type's :gui in a
graphic frame (CTX's :graphic) if it has one, else :text.  An error (an
unknown type, a property wrong, the drawing failing) is drawn in its
place, so a canvas goes on with its other components.  No newline at its
end.  The type's drawing itself when nothing is added to it (a copy cost
an animation's frame a big panel's whole text): change it only once
copied."
  (agent-ui--joined
   (agent-ui--title-text component ctx)
   (condition-case err
       (let* ((type (agent-ui-type (plist-get component :type)))
              (props (agent-ui-check type component))
              (draw (or (and (plist-get ctx :graphic) (agent-ui-type-gui type))
                        (agent-ui-type-text type)))
              (titled (agent-ui--title-text component ctx))
              ;; Its title in its frame: its own, not its children's (a
              ;; panel's: they're drawn with its context), nor its parent's.
              (border-title (agent-ui--border-title component ctx))
              (ctx (if (or border-title (plist-get ctx :border-title))
                       (plist-put (copy-sequence ctx) :border-title border-title)
                     ctx))
              ;; Its title left out: its own, not its children's (a
              ;; panel's, drawn with its context).
              (ctx (if (plist-get ctx :untitled) (plist-put (copy-sequence ctx) :untitled nil) ctx))
              ;; A question's actions beside its Answer: given to it; a
              ;; title over it, said (:titled: room under it, for a type
              ;; drawing an image).
              (ctx (if titled (plist-put (copy-sequence ctx) :titled t) ctx))
              (text (funcall draw props (if (agent-ui--actions-beside-answer-p component)
                                            (plist-put (copy-sequence ctx) :actions (plist-get component :actions))
                                          ctx))))
         (unless (stringp text)
           (agent-ui--fail "%s: its drawing returned %s, not text"
                           (agent-ui-type-name type) (agent-ui--show-value text)))
         ;; A type keeping its own size in bounds (`:whole'): as drawn.
         (if (agent-ui-type-whole type)
             (string-trim-right text "\n+")
           (agent-ui--cap (string-trim-right text "\n+"))))
     (error
      (propertize (concat "⚠ " (agent-ui-error-message err)) 'face 'agent-ui-error)))
   (agent-ui--under-text component ctx)))

(defun agent-ui--joined (before text after)
  "TEXT with BEFORE and AFTER (text, or nil) around it; TEXT itself if none."
  (if (or before after) (concat before text after) text))

;; ====== HELPERS FOR TYPES ======

(defface agent-ui-accent '((t :inherit font-lock-keyword-face))
  "What's going on: a bar filling, a step running.")

(defcustom agent-ui-spinner-frames '("●")
  "The frames of the spinner, one per animation tick.

A spinner's frames, one per animation tick, each a column wide: one, a
dot that stays put while its colour glows (`agent-ui-spinner-pulse'),
picked from a live demo of eight (the gap going round a square,
▟▙▛▜, wasn't liked).  A coding font's glyphs: braille,
⠋⠙⠹..., came from a fallback font whose dots are tiny, every frame alike."
  :type '(repeat string))

(defcustom agent-ui-spinner-pulse 8
  "Number of animation ticks over which the spinner's colour glows.

The spinner's glow: its colour brightening and fading over this many
animation ticks (8: 1.2 s at `agent-ui-animation-interval''s 0.15), from a
fifth of its face's colour, on the background, to all of it.  nil: it keeps
its face's colour (frames that move, ▟▙▛▜, need none)."
  :type '(choice (const :tag "No glow" nil) natnum))

(defun agent-ui-spinner (ctx &optional face)
  "Return the spinner's frame for CTX's tick, in FACE.

The spinner's frame for CTX's tick, in FACE (the accent's by default),
glowing (`agent-ui-spinner-pulse'): its foreground FACE's colour blended
with the background, all of it at tick 0 (a still picture's), a fifth
half a cycle later; FACE's other attributes kept.  In a terminal of fewer
than 256 colours (CTX's :colors), FACE's own: its blends were that
terminal's black half the time, the spinner blinking out."
  (let* ((tick (or (plist-get ctx :tick) 0))
         (face (or face 'agent-ui-accent))
         (frame (elt agent-ui-spinner-frames (mod tick (length agent-ui-spinner-frames))))
         (cycle agent-ui-spinner-pulse)
         (colors (plist-get ctx :colors)))
    (propertize frame 'face
                (if (and (natnump cycle) (> cycle 1)
                         ;; 0: none known (batch).
                         (not (and (natnump colors) (< 0 colors 256))))
                    ;; Rounded: the same colour at the same point of the
                    ;; cycle, rising or falling, and a few colours only.
                    (let ((glow (/ (fround (* 50 (+ 1 (cos (/ (* 2 float-pi (mod tick cycle)) cycle))))) 100)))
                      (list (list :foreground (agent-ui-blend (agent-ui-background) (agent-ui-color face)
                                                              (+ 0.2 (* 0.8 glow))))
                            face))
                  face))))

(defun agent-ui-truncate (string width)
  "STRING cut to WIDTH columns, with … if it's cut."
  (if (<= (string-width string) width)
      string
    (truncate-string-to-width string (max 0 width) nil nil (if (> width 0) "…" ""))))

(defun agent-ui-truncate-middle (string width)
  "Cut STRING to WIDTH columns in its middle.

STRING cut to WIDTH columns in its middle, with …: its start and its end
kept (a path's folder and its file's name)."
  (if (<= (string-width string) width)
      string
    (let* ((room (max 0 (1- width)))
           (head (truncate-string-to-width string (- room (/ room 2))))
           (tail (truncate-string-to-width (reverse string) (/ room 2))))
      (if (> width 0) (concat head "…" (reverse tail)) ""))))

(defun agent-ui-truncate-start (string width)
  "Cut STRING to WIDTH columns at its start.

STRING cut to WIDTH columns at its start, with …: its end kept (a path's
file name: …/parser.c)."
  (cond ((<= (string-width string) width) string)
        ((< width 1) "")
        (t (concat "…" (reverse (truncate-string-to-width (reverse string) (1- width)))))))

(defun agent-ui-untabify (string &optional width)
  "Expand the tabs of STRING to spaces.

STRING with its tabs as spaces up to the next tab stop, every WIDTH
columns (`tab-width''s default, 8): tab-aligned text stays aligned (each
tab 4 spaces, whatever its column, it didn't)."
  (if (not (string-search "\t" string))
      string
    (let ((width (or width (default-value 'tab-width))))
      (mapconcat
       (lambda (line)
         (let ((column 0) (parts (split-string line "\t")) (out nil))
           (while parts
             (push (car parts) out)
             (setq column (+ column (string-width (car parts))))
             (when (cdr parts)
               (let ((spaces (- width (% column width))))
                 (push (make-string spaces ?\s) out)
                 (setq column (+ column spaces))))
             (setq parts (cdr parts)))
           (apply #'concat (nreverse out))))
       (split-string string "\n")
       "\n"))))

(defun agent-ui-wrap (string width)
  "Wrap the lines of STRING that are longer than WIDTH.

STRING with each line longer than WIDTH columns broken at spaces (a word
wider than WIDTH, within it).  Its lines are kept; their properties too.  A
line takes a character at least, even one wider than WIDTH (a CJK one in a
column), and WIDTH is 1 at least: it always moves on.  Past
`agent-ui-max-chars' of it, the rest is left as it is (cut there when
drawn): a line of megabytes is wrapped as quickly as a page."
  (setq width (max 1 width))
  (let ((left agent-ui-max-chars))
    (mapconcat
     (lambda (line)
       (prog1 (if (or (<= left 0) (<= (string-width line) width))
                  line
                (agent-ui--wrap-line line width left))
         (setq left (- left (length line) 1))))
     (split-string string "\n")
     "\n")))

(defun agent-ui-wrap-lines (text width &optional hanging)
  "Wrap TEXT, a line wider than WIDTH, into its lines.

TEXT, a line wider than WIDTH, as its lines WIDTH wide: broken at spaces
\(`agent-ui-wrap'; HANGING: `agent-ui-wrap-hanging', its next lines under its
indent), at most `agent-ui-max-cell-lines' of them, the last ending with …
if there's more.  Only its start is wrapped, enough for those lines: a line
of megabytes as quickly as a sentence."
  (let* ((most (max 1 agent-ui-max-cell-lines))
         (room (* 2 (1+ most) (max 1 width)))
         (part (if (> (length text) room) (substring text 0 room) text))
         (lines (split-string (funcall (if hanging #'agent-ui-wrap-hanging #'agent-ui-wrap) part width) "\n")))
    (when (or (> (length lines) most) (< (length part) (length text)))
      (setq lines (seq-take lines most))
      (setcar (last lines) (agent-ui-truncate (concat (car (last lines)) "…") width)))
    lines))

(defconst agent-ui--hang-regexp
  (concat "\\`[ \t]*\\(?:\\(?:[-*+•◦▪‣]\\|[0-9]+[.)]\\)[ \t]+\\)?"
          "\\(?:\\(?:\\[[ xX]\\]\\|[□☐☑☒✓✔■]\\)[ \t]+\\)?")
  "Start of a line its wrapped lines hang under.

A line's start its wrapped lines hang under: its indent, a list item's
bullet or number, a task's box.")

(defun agent-ui-wrap-hanging (string width)
  "Wrap STRING with each line's next lines hanging under its text.

STRING wrapped as `agent-ui-wrap' does, each line's next lines under its
text's start: after its indent, a list item's bullet or number, a task's
box (they began at column 0: a code line's indent lost, a task's box alone
on its line).  A start wider than half WIDTH: not hung under."
  (setq width (max 1 width))
  (mapconcat
   (lambda (line)
     (if (<= (string-width line) width)
         line
       (string-match agent-ui--hang-regexp line)
       (let* ((head (match-string 0 line))
              (hang (string-width head)))
         (if (or (zerop hang) (> hang (/ width 2)))
             (agent-ui-wrap line width)
           (concat head
                   (replace-regexp-in-string
                    "\n" (concat "\n" (make-string hang ?\s))
                    (agent-ui-wrap (substring line (match-end 0)) (- width hang))
                    t t))))))
   (split-string string "\n")
   "\n"))

(defun agent-ui--wrap-line (line width left)
  "Break LINE, wider than WIDTH, at spaces.

LINE, wider than WIDTH, broken at spaces (see `agent-ui-wrap'), walked
once by index: its first LEFT characters at least, the rest as it is."
  (let ((len (length line))
        (start 0)
        (lines nil))
    (while (and (< start len)
                (> left 0)
                (agent-ui--wrap-wider-p line start width))
      (let* ((end (agent-ui--wrap-head line start width))
             (space (cl-position ?\s line :start start :end end :from-end t))
             (cut (max 1 (cond
                          ;; It ends at a word's end.
                          ((and (< end len) (eq (aref line end) ?\s)) (- end start))
                          ((and space (> space start)) (- space start))
                          (t (- end start))))))
        (push (substring line start (+ start cut)) lines)
        (setq left (- left cut)
              start (+ start cut))
        (while (and (< start len) (eq (aref line start) ?\s))
          (setq start (1+ start)))))
    ;; Nothing left after a cut: no empty line for it.
    (let ((rest (substring line start)))
      (string-join (nreverse (if (and lines (string-empty-p rest)) lines (cons rest lines))) "\n"))))

(defun agent-ui--wrap-wider-p (line start width)
  "Return non-nil if LINE from START is wider than WIDTH columns.

Whether LINE from START is wider than WIDTH columns: measured on enough of
it (a few widths), all of it only when that's narrower but not its end
\(characters of no width, or drawn together)."
  (let* ((len (length line))
         (end (min len (+ start (* 2 width) 8)))
         (wide (string-width line start end)))
    (cond ((> wide width) t)
          ((= end len) nil)
          (t (> (string-width line start len) width)))))

(defun agent-ui--wrap-head (line start width)
  "Return the end of what of LINE from START fits in WIDTH columns.

The end of what of LINE from START fits in WIDTH columns, as
`truncate-string-to-width' cuts it (by `char-width'), but without measuring
the rest of LINE."
  (let ((len (length line))
        (i start) (column 0) (last start))
    (while (and (< i len) (< column width))
      (setq last i
            column (+ column (char-width (aref line i)))
            i (1+ i)))
    ;; The last character went past it: not taken.
    (if (> column width) last i)))

(defun agent-ui-pad (string width &optional align)
  "Pad or cut STRING to WIDTH columns.

STRING in WIDTH columns (cut if wider): ALIGN left (default), right or
center."
  (let* ((string (agent-ui-truncate string width))
         (space (max 0 (- width (string-width string)))))
    (pcase align
      ('right (concat (make-string space ?\s) string))
      ('center (concat (make-string (/ space 2) ?\s) string
                       (make-string (- space (/ space 2)) ?\s)))
      (_ (concat string (make-string space ?\s))))))

(defun agent-ui-format-number (number)
  "Format NUMBER as text.

NUMBER as text: an integer as is, a float with at most 2 decimals; under
1, 3 significant digits (0.004, 0.0112: with 2 decimals they read 0, 0.01)."
  (cond ((integerp number) (number-to-string number))
        ((and (floatp number) (= number (ffloor number)) (< (abs number) 1e15))
         (number-to-string (truncate number)))
        ((floatp number)
         (let ((decimals (if (< (abs number) 1)
                             (+ 2 (ceiling (- (log (abs number) 10))))
                           2)))
           (string-trim-right (string-trim-right (format (format "%%.%df" (min 20 decimals)) number) "0+")
                              "\\.")))
        (t (format "%s" number))))

(defun agent-ui-format-compact (number)
  "Format NUMBER as text in a few characters.

NUMBER as text in a few characters: as `agent-ui-format-number' under
10000, else with 3 significant digits and k, M, B or T (12.3k, 3.46M,
123M): a number that would be cut to fit."
  (let ((size (abs number)))
    (if (or (not (numberp number)) (< size 10000))
        (agent-ui-format-number number)
      (let* ((units '((1e12 . "T") (1e9 . "B") (1e6 . "M") (1e3 . "k")))
             (unit (seq-find (lambda (u) (>= size (car u))) units))
             (scaled (/ number (car unit)))
             ;; 3 significant digits; 999.95k is 1M.
             (digits (cond ((>= (abs scaled) 99.95) 0) ((>= (abs scaled) 9.995) 1) (t 2)))
             (text (format (format "%%.%df" digits) scaled)))
        (when (and (>= (abs (string-to-number text)) 1000) (not (equal (cdr unit) "T")))
          (let ((next (car (seq-filter (lambda (u) (= (car u) (* 1000 (car unit)))) units))))
            (setq text (format "%.2f" (/ number (car next))) unit next)))
        (concat (if (string-search "." text)
                    (string-trim-right (string-trim-right text "0+") "\\.")
                  text)
                (cdr unit))))))

(defvar agent-ui-clock #'float-time
  "Function giving the time now, in seconds.

What gives the time now, in seconds (tests stub it): a progress bar's
rate, a step's time.")

(defun agent-ui-format-duration (seconds)
  "SECONDS as a duration: 8s, 2m 05s, 1h 02m."
  (let ((s (round seconds)))
    (cond ((< s 60) (format "%ds" s))
          ((< s 3600) (format "%dm %02ds" (/ s 60) (% s 60)))
          (t (format "%dh %02dm" (/ s 3600) (/ (% s 3600) 60))))))

(defun agent-ui-format-duration-wait (seconds &optional down)
  "Seconds until `agent-ui-format-duration' shows SECONDS otherwise.
SECONDS counting up as time passes (a time elapsed), or DOWN (a time
left): for a type's :animated, which says how long its drawing stays as
it is.  Under an hour, until the next second shown: 0.3 at 8.2 (8s,
then 9s at 8.5), 0.7 at 8.2 counting down (7s at 7.5); past it, until
the next minute: 54.5 at 3725 (1h 02m, then 1h 03m at 3779.5)."
  (let* ((s (round seconds))
         (unit (if (< s 3600) 1 60))
         (shown (* unit (/ s unit))))
    (max 0 (if down
               (- seconds (- shown 0.5))
             (- (+ shown unit) 0.5 seconds)))))

(defcustom agent-ui-milliseconds-below 1.5
  "Seconds below which a time is shown in milliseconds.

Times taken shorter than this many seconds are shown in milliseconds
\(340ms, 1200ms): a timeline's, a finished step's.  Longer ones, 8s, 2m 05s."
  :type 'number :group 'agent-ui)

(defun agent-ui-format-time-taken (seconds)
  "Format SECONDS something took as a duration.

SECONDS something took (a timeline's task, a finished step): under
`agent-ui-milliseconds-below', milliseconds (340ms; 0.34 s was 0s, 1.2 s
1s); else as `agent-ui-format-duration' (8s, 2m 05s).  Not for times that
tick each second (a running step, a countdown): their last figures would
flicker."
  (let ((ms (round (* 1000 seconds))))
    (if (< ms (* 1000 agent-ui-milliseconds-below))
        (format "%dms" ms)
      (agent-ui-format-duration seconds))))

;; A click on a button is mouse-2 (as button.el's): one on a link (follow-link)
;; quicker than `mouse-1-click-follows-link' is made mouse-2, Evil's
;; down-mouse-1 selecting again the window clicked from.  Unbound, it was the
;; global `mouse-yank-primary': the selection pasted at point there (with
;; `mouse-yank-at-point', a session's prompt), the button not pressed.
;; The press (down-mouse-1) is the global drag's, or Evil's (which win over a
;; text property's keymap): it leaves an active mark at the click, a region
;; the button's press drops (`agent-ui-button-press'; the action's redraw
;; moved that mark to the component's start: everything above the button
;; highlighted, a visual selection with Evil).
(defvar-keymap agent-ui-button-map
  :doc "Keys of a component's button: its action."
  "RET" #'agent-ui-button-press
  "<mouse-1>" #'agent-ui-button-press
  "<mouse-2>" #'agent-ui-button-press
  "<follow-link>" 'mouse-face)

(defun agent-ui-button (text action &optional help)
  "Make TEXT a button calling ACTION.

TEXT, a button: RET or a click on it calls ACTION (a function of no
argument); HELP said in the echo area."
  (propertize text
              'agent-ui-action action
              'keymap agent-ui-button-map
              'mouse-face 'highlight
              'help-echo (or help "RET: open")))

(defconst agent-ui--button-icons '(?▶ ?⏵)
  "A button's icons: the first its frame's font has, else the last.")

(defvar agent-ui--button-icon (make-hash-table :test #'eq :weakness 'key)
  "The icon of each frame's buttons, by frame: (FONT . ICON).
FONT the frame's default font it was found with.")

(defun agent-ui-button-icon ()
  "Return the icon before a button's label in the selected frame.

In a graphical frame, the first of `agent-ui--button-icons' its default
font has, else the last: \"▶\" in JetBrains Mono, \"⏵\" (from another
font) in one without ▶.  Found once a frame, again when its font changes.
In a terminal, whose font isn't known, \"⏵\"."
  (if (not (display-graphic-p))
      "⏵"
    (let ((font (face-attribute 'default :font))
          (found (gethash (selected-frame) agent-ui--button-icon)))
      (if (and found (equal (car found) font))
          (cdr found)
        (cdr (puthash (selected-frame)
                      (cons font (string (or (and (fontp font)
                                                  (seq-find (lambda (icon) (font-has-char-p font icon))
                                                            agent-ui--button-icons))
                                             (car (last agent-ui--button-icons)))))
                      agent-ui--button-icon))))))

(defun agent-ui-button-label (label &optional face)
  "Return LABEL after a button's icon, each in its face.

The icon (`agent-ui-button-icon') and the space after it in
`agent-ui-action-icon', not underlined; LABEL in `agent-ui-action':
\"⏵ Fix it\", \"Fix it\" underlined.  FACE, a button's own colour
\(`agent-ui-error': a risky one's), for both: LABEL in FACE, the icon in
FACE not underlined.  Made a button with `agent-ui-button'."
  (concat (propertize (concat (agent-ui-button-icon) " ")
                      ;; A face list, not (:inherit FACE ...): a snapshot
                      ;; and --ansi read a plist's own colours, not what it
                      ;; inherits.
                      'face (if face (list '(:underline nil) face) 'agent-ui-action-icon))
          (propertize label 'face (or face 'agent-ui-action))))

(defun agent-ui-button-row (buttons width &optional indent)
  "Lay out BUTTONS as a row of lines.

BUTTONS (texts: buttons, or a word beside them) on a line led by INDENT
\(\"\" by default), three spaces between them; broken between them onto
more lines, each led by INDENT, where a line would be wider than WIDTH (nil:
never).  One wider than that alone on its line, cut to it, still a button.
A canvas cuts its lines at its width: a row of buttons wider than it lost
the last ones."
  (let ((indent (or indent ""))
        (lines nil)
        (line nil))
    (dolist (button (delq nil buttons))
      (let* ((room (and width (max 1 (- width (string-width indent)))))
             (button (if (and room (> (string-width button) room))
                         (agent-ui--cut-button button room)
                       button)))
        (if (and line room (> (+ (string-width line) 3 (string-width button)) room))
            (progn (push line lines) (setq line button))
          (setq line (if line (concat line "   " button) button)))))
    (when line (push line lines))
    (mapconcat (lambda (line) (concat indent line)) (nreverse lines) "\n")))

(defun agent-ui--cut-button (button width)
  "BUTTON cut to WIDTH columns with …, the … pressing it too."
  (let* ((cut (truncate-string-to-width button width nil nil "…"))
         (end (length cut)))
    (when (> end 0)
      (set-text-properties (1- end) end (text-properties-at (max 0 (- end 2)) cut) cut)
      (unless (get-text-property (1- end) 'agent-ui-action cut)
        (set-text-properties (1- end) end (text-properties-at 0 button) cut)))
    cut))

(defvar agent-ui-act-unfocused nil
  "Non-nil while a prompt is sent to a session other than by a key press.
A live slider's timer, a type's review: `agent-shell' then neither selects
nor shows the session's window (`agent-shell-insert''s :no-focus): the
user, typing elsewhere, keeps their window and their keys.")

(defvar agent-ui-pressed nil
  "The component whose button's action is running.

While a button's action runs: the key of the component it's on, in its
canvas (its id; in a section, SECTION/ID), or nil.")

;; ITS HOOKS ARE YOURS
;; A hook of Agent UI (`agent-ui-changed-hook', `agent-ui-shown-functions'...)
;; is yours: its own handlers aren't added to it as its files load, but
;; called first where it runs, in their order (each once its file is
;; loaded: a type's, the review's, when first used).

(defun agent-ui--call-alone (fn args)
  "Call FN with ARGS; an error it signals said in *Messages*, nil returned."
  (condition-case err
      (apply fn args)
    (error (message "Agent UI: %s failed: %s"
                    (if (symbolp fn) fn "a hook's function") (error-message-string err))
           nil)))

(defun agent-ui--run-hook (handlers hook &rest args)
  "Call HANDLERS (Agent UI's own, those loaded) with ARGS, then HOOK's.
Each on its own (`agent-ui--call-alone'): one signalling an error is said
in *Messages*, the others called all the same.  They're called once a
change is done (a component shown, removed...): one failing (the pane
laid out in a window being deleted) made the request that was done reply
it failed, and stopped the others (the canvas saved, a finished one's
countdown)."
  (dolist (handler handlers)
    (when (fboundp handler)
      (agent-ui--call-alone handler args)))
  (apply #'run-hook-wrapped hook (lambda (fn &rest args) (agent-ui--call-alone fn args) nil) args))

(defun agent-ui--run-hook-until-success (handlers hook &rest args)
  "The first non-nil of HANDLERS (Agent UI's own, those loaded), then HOOK's.
Each called with ARGS, until one returns non-nil: its value."
  (or (seq-some (lambda (handler) (and (fboundp handler) (apply handler args))) handlers)
      (apply #'run-hook-with-args-until-success hook args)))

(defvar agent-ui-before-press-hook nil
  "Run in a button's buffer before its action is looked up.
A canvas draws what changed first (agent-ui-canvas.el), so the action is
its current drawing's, not the one before a change just made (pressed
again at once).")

(defun agent-ui--key-at (pos &optional object)
  "The key of the component drawn at POS (of OBJECT: a buffer, a string).
Its id; in a section, SECTION/ID; a panel's child's (`agent-ui-child'), in
its panel's section, if it's in one: its own, not its panel's.  Nil if
none is drawn there."
  (let ((top (get-text-property pos 'agent-ui-id object))
        (child (get-text-property pos 'agent-ui-child object)))
    (cond ((not child) top)
          ((and (stringp top) (string-search "/" top))
           (concat (substring top 0 (string-search "/" top)) "/" child))
          (t child))))

(defun agent-ui-button-press (&optional event)
  "Call the action of the button at point (or EVENT's).
A click: the region its press left (see `agent-ui-button-map') dropped first."
  (interactive (list last-nonmenu-event))
  (let ((buffer (if (mouse-event-p event) (window-buffer (posn-window (event-end event))) (current-buffer))))
    (with-current-buffer buffer
      (when (mouse-event-p event)
        (deactivate-mark))
      (agent-ui--run-hook '(agent-ui--flush-before-press) 'agent-ui-before-press-hook)))
  (let* ((pos (if (mouse-event-p event) (posn-point (event-end event)) (point)))
         (buffer (if (mouse-event-p event) (window-buffer (posn-window (event-end event))) (current-buffer)))
         (action (get-text-property pos 'agent-ui-action buffer)))
    ;; In the button's buffer: its action may ask it (a canvas: its session,
    ;; or its component's, `agent-ui-pressed': a panel's child's its own).
    (if action
        (with-current-buffer buffer
          (let ((agent-ui-pressed (agent-ui--key-at pos)))
            (funcall action)))
      (user-error "Nothing to do here"))))

;; An image is one character: what's clicked in it is told by where.

(defvar-keymap agent-ui--spot-map
  :doc "Keys of an image with spots to click (`agent-ui--spots')."
  "<mouse-1>" #'agent-ui--spot-press)

(defun agent-ui--spots (image spots help)
  "IMAGE (text showing one) with SPOTS to click, HELP said over it.
A spot is (X Y WIDTH HEIGHT ACTION), in the image's pixels: a click in it
calls ACTION, a function of no argument; where two overlap, the first's.
A slice of the image has them all: Emacs says where a click in it is in the
whole image."
  (propertize image 'agent-ui-spots spots 'keymap agent-ui--spot-map 'help-echo help))

(defun agent-ui--spot-press (event)
  "Call the action of the spot EVENT clicked in an image.
Outside them, a click as any other: point goes there."
  (interactive "e")
  (pcase-let* ((end (event-end event))
               (buffer (window-buffer (posn-window end)))
               (`(,x . ,y) (posn-object-x-y end))
               (spot (seq-find (pcase-lambda (`(,left ,top ,width ,height . ,_))
                                 (and x y (<= left x (+ left width)) (<= top y (+ top height))))
                               (get-text-property (posn-point end) 'agent-ui-spots buffer))))
    (if (not spot)
        (mouse-set-point event)
      (agent-ui--press-spot buffer (posn-point end) (nth 4 spot)))))

(defun agent-ui--press-spot (buffer pos action)
  "Call ACTION, a spot's of the image at POS in BUFFER, as a button's."
  (with-current-buffer buffer
    (deactivate-mark)
    (let ((agent-ui-pressed (agent-ui--key-at pos)))
      (agent-ui--run-hook '(agent-ui--flush-before-press) 'agent-ui-before-press-hook)
      (funcall action))))

(defun agent-ui-cell (value)
  "Format VALUE (a JSON scalar) as text.

VALUE (a JSON scalar) as text: a number formatted, true and false, null
empty."
  (cond ((null value) "")
        ((eq value t) "true")
        ((eq value :false) "false")
        ((numberp value) (agent-ui-format-number value))
        ((stringp value) value)
        (t (format "%s" value))))

;; ====== BADGES ======
;; A pill (a rounded tag: PASSED, P1, a label, a count in it) and a pie (a
;; compact progress), for any type.  Their text, as wide in a terminal as in
;; the GUI, where an SVG (svg.el, sized from the context's :char-width and
;; :line-height, in the theme's colours) shows over it: the text stays
;; underneath (searched, copied, a snapshot's).

(defun agent-ui-color (face)
  "Return FACE's foreground as a colour for SVG.

FACE's foreground as a colour for SVG (a grey where faces have none: in
batch)."
  (let ((color (face-foreground face nil 'default)))
    (if (and (stringp color) (not (string-prefix-p "unspecified" color))) color "#888888")))

(defun agent-ui-background ()
  "The default face's background, for SVG (black where there's none)."
  (let ((color (face-background 'default nil t)))
    (if (and (stringp color) (not (string-prefix-p "unspecified" color))) color "#000000")))

(defun agent-ui-blend (a b share)
  "Colour A with SHARE (0 to 1) of colour B in it."
  (let ((ra (color-name-to-rgb a)) (rb (color-name-to-rgb b)))
    (if (and ra rb)
        (apply #'color-rgb-to-hex (append (cl-mapcar (lambda (x y) (+ (* x (- 1 share)) (* y share))) ra rb)
                                          '(2)))
      a)))

(defun agent-ui-image (image)
  "Return IMAGE without a background of its own.

IMAGE (`create-image''s) without a background of its own: its transparent
parts show what's behind them, the buffer's background, or a selection's
\(solaire-mode gives every image its buffer's background: a selection left
it out, gaps in it)."
  (cons (car image) (agent-ui--plist-delete (cdr image) :background)))

(defun agent-ui-svg-image (svg)
  "Return SVG as an image on its line.

SVG as an image on its line (centred on it), without a background of its
own (`agent-ui-image')."
  (agent-ui-image (create-image (agent-ui-svg-string svg) 'svg t :scale 1 :ascent 'center)))

(defvar agent-ui--svg-buffer nil
  "The buffer SVGs are printed in (`agent-ui-svg-string'), kept.")

(defun agent-ui-svg-string (svg)
  "Return SVG's text, as `svg-print' writes it.
Printed in a buffer kept for it: `svg-image''s, made and killed for each
image, took most of an animated bar's frame in the GUI (a buffer killed
is slow among many)."
  (unless (buffer-live-p agent-ui--svg-buffer)
    (setq agent-ui--svg-buffer (generate-new-buffer " *agent-ui-svg*" t)))
  (with-current-buffer agent-ui--svg-buffer
    (erase-buffer)
    (svg-print svg)
    (buffer-string)))

;; THE SVGS' TEXT: drawn by librsvg, the editor's by the system.  On macOS its
;; font smoothing thickens the editor's strokes (light text on a dark
;; background most); librsvg's aren't: at the same weight, the SVGs' letters
;; (a chart's, a graph's) read thin, grey and soft beside the editor's, on a
;; 1x screen most.  SemiBold was the closest of Regular, Medium, SemiBold and
;; Regular outlined, seen side by side.  Elsewhere (Linux) both are drawn alike.
(defcustom agent-ui-svg-font-weight (if (eq system-type 'darwin) 600 400)
  "Font weight of the text in Agent UI's SVG images.

The weight of the text in Agent UI's SVG images (charts, graphs,
timelines, gauges, chips, panels' rows, snapshots, Mermaid diagrams): 400
regular, 600 SemiBold.  Bold text stays bold."
  :type 'integer :group 'agent-ui)

(defun agent-ui-svg-font ()
  "The default face's family, for SVG text."
  (let ((family (face-attribute 'default :family nil t)))
    (if (and (stringp family) (not (member family '("default" "unspecified")))) family "monospace")))

(defun agent-ui-svg-text-width (text size)
  "Return about how wide TEXT is in an SVG at font SIZE.

About how wide TEXT is in an SVG at font SIZE (pixels): a character of a
monospace font 0.6 of its size."
  (* 0.6 size (string-width text)))

(defun agent-ui-svg-fit-size (text size width)
  "Return SIZE, or less if TEXT is wider at it than WIDTH pixels.

SIZE, or less if TEXT is wider at it than WIDTH pixels (see
`agent-ui-svg-text-width'): its font size fitting it there."
  (min size (/ width (* 0.6 (max 1 (string-width text))))))

;; ====== GLYPHS IN THEIR CELLS ======
;; In the GUI, a character the default font lacks comes from another font,
;; often wider or narrower than its columns (✎ 17 pixels where a column is
;; 11, ⏵ 10), and taller (⏵'s font: a line 28 pixels high, not 25): what
;; follows it on its line moved by as much, a panel's border, the │ between
;; a row's children a few pixels out of line, with a gap in it on that line.
;; Text going into a buffer is evened out: such a glyph drawn as large as a
;; line holds (its line as high as the others), the space beside it as much
;; narrower or wider as it is, what follows it at its column again.  A symbol
;; sits where its own font puts it, often a pixel or two lower than the
;; text's middle (a nerd icon's circle under the digits' baseline): it's
;; raised to the middle of the text's capitals.

(defvar agent-ui--glyphs (make-hash-table :test #'equal)
  "Cache of how glyphs are shown, measured.

How glyphs are shown, measured: (CHAR FACE) to (WIDTH HEIGHT RAISE), its
width in pixels at HEIGHT, the size it's drawn at (nil: its own), RAISE
the factor raising it (nil: none).")

(defvar agent-ui--glyphs-font nil
  "The font the glyphs in `agent-ui--glyphs' were measured with.")

(defconst agent-ui--glyph-heights '(0.95 0.9 0.85 0.8 0.75 0.7 0.65 0.6 0.55 0.5)
  "The sizes a glyph taller than a line is tried at, the largest first.")

(defun agent-ui--glyph-offset (char face height)
  "Pixels CHAR with FACE at HEIGHT is raised by to sit with the text.

Pixels CHAR with FACE, drawn at HEIGHT (nil: its own size), is raised by
for its middle to be the text's capitals' (the default font's), or nil:
none.  Only a symbol of another font than the text's: a nerd icon's ink
from 3 pixels under the baseline to 11 over it, its middle 4, beside
capitals 10 high, their middle 5, is raised by 1.  Not one drawn to its
cell's edges, its place there its meaning (box drawing, blocks, braille):
a line of them would no longer join."
  (when-let* (((display-graphic-p))
              ((memq (get-char-code-property char 'general-category) '(So Sm Co)))
              ((not (or (<= #x2500 char #x259f) (<= #x2800 char #x28ff) (<= #x1fb00 char #x1fbff))))
              (text (font-at 0 nil "H"))
              (glyph (propertize (string char) 'face face))
              (font (font-at 0 nil glyph))
              ((not (equal (font-get font :family) (font-get text :family))))
              (ink (aref (font-get-glyphs font 0 1 glyph) 0))
              (capital (aref (font-get-glyphs text 0 1 "H") 0))
              ;; A glyph's ascent and descent (7 and 8): its ink's, around
              ;; the baseline; a smaller size scales them.
              (pixels (round (- (- (aref capital 7) (aref capital 8))
                                (* (or height 1) (- (aref ink 7) (aref ink 8))))
                             2))
              ((/= pixels 0)))
    pixels))

(defun agent-ui--glyph-measure (char face buffer)
  "How CHAR with FACE is shown in BUFFER (its face remappings).

How CHAR with FACE is shown in BUFFER (its face remappings): (WIDTH
HEIGHT RAISE), HEIGHT the largest of `agent-ui--glyph-heights' drawing it
no taller than a line of the default font, nil if it is no taller (or
none does), WIDTH in pixels at that size, RAISE the factor of a `raise'
display moving it by `agent-ui--glyph-offset''s pixels, nil if none (or
its line would be higher then).  (14 0.8 0.08): 14 pixels wide at 0.8 of
its size, raised a pixel."
  (let ((remapping (and (buffer-live-p buffer) (buffer-local-value 'face-remapping-alist buffer))))
    (with-current-buffer (get-buffer-create " *agent-ui-glyphs*")
      (setq-local face-remapping-alist remapping)
      (cl-flet ((size (&optional glyph height raise)
                  ;; Beside a character of the default font: the line's
                  ;; height is the taller of both.
                  (erase-buffer)
                  (insert "x")
                  (when glyph
                    (insert (propertize (string glyph) 'face face
                                        'display (delq nil (list (and height `(height ,height))
                                                                 (and raise `(raise ,raise)))))))
                  (buffer-text-pixel-size nil nil t)))
        (let* ((x (size))
               (line (cdr x))
               (own (size char))
               (height (and (> (cdr own) line)
                            (cl-loop for height in agent-ui--glyph-heights
                                     when (<= (cdr (size char height)) line) return height)))
               (pixels (agent-ui--glyph-offset char face height))
               ;; A `raise''s unit (the height of FACE's font, at HEIGHT):
               ;; how much higher the line gets with the glyph raised far
               ;; above it by one more.
               (unit (and pixels (- (cdr (size char height 3)) (cdr (size char height 2)))))
               ;; Half a pixel more: Emacs drops a raise's fraction of a pixel.
               (raise (and pixels (> unit 0) (/ (+ pixels (if (> pixels 0) 0.5 -0.5)) unit))))
          (list (- (car (if height (size char height) own)) (car x))
                height
                (and raise (<= (cdr (size char height raise)) line) raise)))))))

(defun agent-ui--glyph (char face buffer)
  "Return how CHAR with FACE is shown in BUFFER.

How CHAR with FACE is shown in BUFFER: (WIDTH HEIGHT RAISE), as
`agent-ui--glyph-measure' says, measured once a font."
  (let ((font (list (frame-char-width) (frame-char-height) (face-font 'default))))
    (unless (equal font agent-ui--glyphs-font)
      (clrhash agent-ui--glyphs)
      (setq agent-ui--glyphs-font font)))
  (let ((key (list char face)))
    (or (gethash key agent-ui--glyphs)
        (puthash key (agent-ui--glyph-measure char face buffer) agent-ui--glyphs))))

(defun agent-ui--plain-space-p (text pos)
  "Whether TEXT has a space at POS, showing nothing else (not an image's)."
  (and (>= pos 0) (< pos (length text))
       (eq (aref text pos) ?\s)
       (not (get-text-property pos 'display text))))

(defun agent-ui-even-glyphs (text &optional buffer)
  "TEXT, going into BUFFER (default: the current one), evened out in the GUI:
a glyph taller than a line drawn smaller, as large as a line holds; a
symbol of another font raised (or lowered) to the middle of the text's
capitals (`agent-ui--glyph-offset'); what follows a glyph of another width
than its columns at its column again, the space after it (else before it)
as much narrower or wider; a narrower one with no space beside it padded
to its columns.  A copy; TEXT itself in a terminal, where a glyph is its
cell."
  (if (not (display-graphic-p))
      text
    (let ((text (copy-sequence text))
          (buffer (or buffer (current-buffer)))
          (cw (frame-char-width))
          (spaces nil)
          (pos 0))
      (while (setq pos (string-match "[^\000-\177]" text pos))
        (let ((char (aref text pos)))
          (unless (get-text-property pos 'display text)
            (pcase-let* ((columns (* cw (char-width char)))
                         (`(,width ,height ,raise) (agent-ui--glyph char (get-text-property pos 'face text) buffer))
                         (delta (- columns width))
                         (space (and (/= delta 0)
                                     (cond ((agent-ui--plain-space-p text (1+ pos)) (1+ pos))
                                           ((agent-ui--plain-space-p text (1- pos)) (1- pos)))))
                         (display
                          (delq nil (list (and height `(height ,height))
                                          (and raise `(raise ,raise))
                                          ;; Its own list: `min-width' tells
                                          ;; its ranges apart by it.
                                          (and (not space) (> delta 0)
                                               (list 'min-width (list (list columns))))))))
              (when space
                (setf (alist-get space spaces) (+ delta (alist-get space spaces 0))))
              (when display
                (put-text-property pos (1+ pos) 'display (if (cdr display) display (car display)) text)))))
        (setq pos (1+ pos)))
      (pcase-dolist (`(,space . ,delta) spaces)
        (put-text-property space (1+ space) 'display `(space :width (,(max 0 (+ cw delta)))) text))
      text)))

(defun agent-ui--gui-p (ctx)
  "Whether CTX draws for the GUI (and knows its cells' size)."
  (and (plist-get ctx :graphic) (plist-get ctx :char-width) (plist-get ctx :line-height) t))

(defun agent-ui-face (name)
  "Return the face a type's face NAME says.

The face a type's face NAME says (a symbol or a string): plain, muted,
success, warning, error, accent; nil for plain or another."
  (pcase (if (stringp name) (intern-soft name) name)
    ('muted 'agent-ui-muted)
    ('success 'agent-ui-success)
    ('warning 'agent-ui-warning)
    ('error 'agent-ui-error)
    ('accent 'agent-ui-accent)
    (_ nil)))

(cl-defun agent-ui-pill (label ctx &key (face 'agent-ui-accent) filled count)
  "Return LABEL as a pill in FACE.

LABEL as a pill in FACE (a face, or a colour: \"#d19a66\"): FILLED (its
colour behind it) or outlined; COUNT after it.  Its text \" LABEL COUNT \"
\(filled: FACE's colour behind) or \"[LABEL COUNT]\", as wide either way; in
the GUI (CTX), a rounded tag over it."
  (let* ((count (and count (format "%s" (if (numberp count) (agent-ui-format-number count) count))))
         (inner (concat label (if count (concat " " count) "")))
         (color (and (stringp face) face))
         (face (if color `(:foreground ,color) face))
         (on (if color `(:foreground ,color :inverse-video t) `(:inherit ,face :inverse-video t)))
         (text (if filled
                   (propertize (concat " " inner " ") 'face on)
                 (concat (propertize "[" 'face 'agent-ui-muted)
                         (propertize label 'face face)
                         (if count (propertize (concat " " count) 'face 'agent-ui-muted) "")
                         (propertize "]" 'face 'agent-ui-muted)))))
    (if (not (agent-ui--gui-p ctx))
        text
      (let* ((cw (plist-get ctx :char-width))
             (lh (plist-get ctx :line-height))
             (w (* cw (string-width text)))
             (color (or color (agent-ui-color face)))
             (bg (agent-ui-background))
             (svg (svg-create w lh)))
        (svg-rectangle svg 0.5 1.5 (- w 1) (- lh 3) :rx (/ (- lh 3) 2.0)
                       :fill (if filled color (agent-ui-blend bg color 0.14))
                       :stroke color :stroke-width 1)
        (svg-text svg inner :x (/ w 2.0) :y (* 0.72 lh) :text-anchor "middle"
                  :font-size (round (* 0.7 lh)) :font-family (agent-ui-svg-font)
                  :font-weight agent-ui-svg-font-weight :fill (if filled bg color))
        (propertize text 'display (agent-ui-svg-image svg))))))

(defun agent-ui-pie (fraction ctx &optional face)
  "FRACTION (0 to 1) as a pie in FACE (the accent's by default), two columns:
its text a quarter's glyph (○◔◑◕●) and a space; in the GUI (CTX), a pie
over it."
  (let* ((face (or face 'agent-ui-accent))
         (f (max 0.0 (min 1.0 (float fraction))))
         (text (concat (propertize (string (aref "○◔◑◕●" (round (* f 4)))) 'face face) " ")))
    (if (not (agent-ui--gui-p ctx))
        text
      (let* ((cw (plist-get ctx :char-width))
             (lh (plist-get ctx :line-height))
             (w (* 2 cw))
             (r (- (/ (min w lh) 2.0) 1.5))
             (cx (/ w 2.0)) (cy (/ lh 2.0))
             (color (agent-ui-color face))
             (svg (svg-create w lh)))
        (svg-circle svg cx cy r :fill (agent-ui-blend (agent-ui-background) color 0.2)
                    :stroke color :stroke-width 1)
        (cond
         ((>= f 1.0) (svg-circle svg cx cy r :fill color))
         ((> f 0.0)
          (let* ((angle (* 2 float-pi f))
                 (ex (+ cx (* r (sin angle))))
                 (ey (- cy (* r (cos angle)))))
            (svg-node svg 'path :fill color
                      :d (format "M %.2f %.2f L %.2f %.2f A %.2f %.2f 0 %d 1 %.2f %.2f Z"
                                 cx cy cx (- cy r) r r (if (> f 0.5) 1 0) ex ey)))))
        (propertize text 'display (agent-ui-svg-image svg))))))

(defun agent-ui-inert (component ctx &optional width)
  "Draw COMPONENT inside another, as a still picture.

COMPONENT drawn inside another (a confirm's diff, a compare's option),
CTX the outer one's (WIDTH wide, if given): a still picture of it, no
buttons, nothing to comment on (its lines' file and number taken off): what
they'd do would go to the outer component, which takes none of it."
  (let* ((ctx (plist-put (copy-sequence ctx) :still t))
         (ctx (if width (plist-put ctx :width width) ctx))
         (text (copy-sequence (agent-ui-render component ctx))))
    (remove-list-of-text-properties 0 (length text) '(agent-ui-line agent-ui-file) text)
    text))

;; ====== JSON ======

(defun agent-ui-parse-json (string)
  "Parse STRING, JSON, as Lisp.

STRING, JSON, as Lisp: objects as plists (keys as keywords), arrays as
lists, null as nil, false as :false (see `agent-ui-check')."
  (condition-case err
      (json-parse-string string :object-type 'plist :array-type 'list
                         :null-object nil :false-object :false)
    (json-error
     (agent-ui--fail "bad JSON: %s" (error-message-string err)))))

(defun agent-ui--plist-p (value)
  "Return non-nil if VALUE is a plist with keyword keys."
  (and (consp value)
       (keywordp (car value))
       (proper-list-p value)
       (cl-evenp (length value))
       (cl-loop for (k _) on value by #'cddr always (keywordp k))))

(defun agent-ui--json-string (string)
  "Return STRING as `json-serialize' takes it.

STRING as `json-serialize' takes it: what isn't a character of Unicode
\(raw bytes, from a file or a command printing what isn't UTF-8, a
surrogate) as U+FFFD; a unibyte one read as UTF-8 (it refuses them)."
  (if (not (string-match-p "[^\0-\177]" string))
      string
    (let ((string (if (multibyte-string-p string) string (decode-coding-string string 'utf-8))))
      (if (ignore-error wrong-type-argument (ignore (json-serialize string)) t)
          string
        (apply #'string (mapcar (lambda (c) (if (or (> c #x10FFFF) (<= #xD800 c #xDFFF)) #xFFFD c))
                                string))))))

(defun agent-ui-to-json (value)
  "Return VALUE as `json-serialize' takes it.

VALUE as `json-serialize' takes it: plists as objects, other lists as
arrays, symbols as strings, nil as null; a string's raw bytes as U+FFFD
\(see `agent-ui--json-string'); an alist of numbers to atoms ((0 . 2)
\(1 . 5)) as an object, its keys as strings (a count by index)."
  (cond
   ((eq value t) t)
   ((memq value '(nil :null)) :null)
   ((eq value :false) :false)
   ((stringp value) (agent-ui--json-string value))
   ;; A list with :false (JSON's false) as a key isn't a plist: a row
   ;; [false, "beta"] is an array.
   ((and (agent-ui--plist-p value)
         (not (cl-loop for (k _) on value by #'cddr thereis (memq k '(:false :null)))))
    (cl-loop for (k v) on value by #'cddr nconc (list k (agent-ui-to-json v))))
   ;; Dotted pairs only: ((1 2) (3 4)), a matrix's rows, is an array.
   ((and (consp value) (proper-list-p value)
         (seq-every-p (lambda (pair) (and (consp pair) (numberp (car pair)) (atom (cdr pair)))) value))
    (cl-loop for (k . v) in value nconc (list (intern (format ":%s" k)) (agent-ui-to-json v))))
   ((consp value) (vconcat (mapcar #'agent-ui-to-json value)))
   ((vectorp value) (vconcat (mapcar #'agent-ui-to-json value)))
   ((keywordp value) (substring (symbol-name value) 1))
   ((symbolp value) (agent-ui--json-string (symbol-name value)))
   (t value)))

;; ====== THE CATALOG ======

(defvar agent-ui-catalog-built-in)

(defun agent-ui-catalog ()
  "Return the component types, for the agent.

The component types, for the agent: a list of plists (:name :doc :props
:example), ready for `agent-ui-to-json'.  A built-in type not loaded yet:
its entry as made with the package (`agent-ui-catalog-built-in'), its file
left unloaded; a session's start asked for the catalog (its MCP server),
which loaded every type's file."
  (mapcar (lambda (name)
            (or (and (not (gethash name agent-ui--types))
                     (agent-ui--built-in-entry name))
                (agent-ui-catalog-entry name (agent-ui-type name))))
          (agent-ui-types)))

(defun agent-ui--built-in-entry (name)
  "The catalog's entry for type NAME made with the package, if it's built in.
Built in: its file is Agent UI's own (agent-ui-NAME.el), as
agent-ui-components.el autoloads it; nil for another."
  (when (eq (alist-get name agent-ui--type-features) (intern (format "agent-ui-%s" name)))
    (require 'agent-ui-catalog)
    (alist-get name agent-ui-catalog-built-in)))

(defun agent-ui-catalog-entry (name type)
  "The catalog's entry for TYPE, named NAME (see `agent-ui-catalog')."
  (append
   (list :name (symbol-name name)
         :doc (agent-ui-type-doc type)
         :props (vconcat
                 (mapcar (lambda (p)
                           (append
                            (list :name (substring (symbol-name (agent-ui-prop-key p)) 1)
                                  :kind (agent-ui--kind-name (agent-ui-prop-kind p))
                                  :doc (agent-ui-prop-doc p))
                            (when (agent-ui-prop-required p) (list :required t))
                            (when (agent-ui-prop-default p)
                              (list :default (agent-ui-to-json (agent-ui-prop-default p))))))
                         (agent-ui-type-props type))))
   (when (agent-ui-type-example type)
     (list :example (agent-ui-to-json
                     (append (list :type (symbol-name name))
                             (agent-ui-type-example type)))))))


(provide 'agent-ui-core)

;;; agent-ui-core.el ends here
