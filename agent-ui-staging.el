;;; agent-ui-staging.el --- Types and handlers the agent makes, staged for review  -*- lexical-binding: t; -*-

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

;; Agent UI's component types made by the agent, and its handlers (what a
;; slider or an action calls, agent-ui-handler.el): staged, then kept or
;; discarded by the user.
;;
;; The agent sends one's code (bin/agent-ui define FILE): one
;; `agent-ui-define', or one `agent-ui-define-handler', and the definitions
;; it uses, named after it.  Both are files NAME.el in the same folders: a
;; name is one or the other's.  It's checked (its forms, its name: read,
;; never evaluated) and written to `agent-ui-staging-directory', where it
;; waits for the user's review (`agent-ui-review'): nothing of it is
;; compiled, loaded or run before then, as all of it is the agent's code (a
;; defvar's value, eval-when-compile run by the compiler, its drawing).
;; Keeping it is the user's yes: it's compiled (errors refuse it), loaded,
;; its example drawn (a handler has none, and isn't called), and its file
;; moved to `agent-ui-kept-directory', loaded at each start.  Discarding it deletes
;; it.  Either way the agent that made it is told
;; (`agent-ui-type-reviewed-functions'): kept, its example's drawing and its
;; warnings; else why.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-ui-canvas)
(require 'bytecomp)

(declare-function agent-ui-handler-p "agent-ui-handler" (name))
(declare-function agent-ui-undefine-handler "agent-ui-handler" (name))

;; ====== VARIABLES ======

(defcustom agent-ui-staging-requires '(cl-lib subr-x seq map pcase rx svg)
  "What a type or a handler the agent made may `require'."
  :type '(repeat symbol) :group 'agent-ui)

(defvar agent-ui-staged-functions nil
  "Called with a type's or a handler's name (a symbol) once the agent staged it.")

(defconst agent-ui--staged-handlers
  '(agent-ui-review--staged)
  "Agent UI's own, called first where `agent-ui-staged-functions' runs:
its review's list (agent-ui-review.el, once loaded).")

(defvar agent-ui-kept-functions nil
  "Called with a type's or a handler's name and its file once the user kept it.")

(defvar agent-ui-type-reviewed-functions nil
  "Called once the user reviewed a type or a handler the agent made.
Called with its NAME (a symbol), what to tell the agent that made
it (TEXT: kept, its example drawn and its warnings; discarded; or why it
couldn't be kept) and the canvas of the session that made it (a name, or
nil).  agent-ui-agent.el puts TEXT into that session's prompt.")

(defconst agent-ui--type-reviewed-handlers
  '(agent-ui--tell-type-reviewed)
  "Agent UI's own, called first where `agent-ui-type-reviewed-functions' runs:
its agent told (agent-ui-agent.el).")

(defvar agent-ui--staged-by (make-hash-table :test #'eq)
  "The staged types' sessions: each name's, its session's canvas (a name).")

(defconst agent-ui--definers
  '(defun defsubst cl-defun defmacro defconst defvar defvar-local defface defcustom
    declare-function)
  "What a type's or a handler's other forms may be: definitions, named after it.")

;; ====== WHERE TYPES ARE ======

(defun agent-ui-staged-p (name)
  "Whether the type NAME is one the agent made, waiting for the user's review."
  (file-exists-p (expand-file-name (format "%s.el" name) agent-ui-staging-directory)))

(defun agent-ui-staged-files ()
  "The staged types' files, newest first: none is loaded before it's kept."
  (sort (agent-ui--type-files agent-ui-staging-directory)
        (lambda (a b) (time-less-p (file-attribute-modification-time (file-attributes b))
                                   (file-attribute-modification-time (file-attributes a))))))

(defun agent-ui-load-kept ()
  "Load the types and handlers the user kept (`agent-ui-kept-directory').
One that fails to load is said, the others go on."
  (dolist (file (agent-ui--type-files agent-ui-kept-directory))
    (condition-case err
        (load file nil t)
      (error (message "Agent UI: the kept %s %s doesn't load: %s" (agent-ui-staged-kind file)
                      (file-name-base file) (error-message-string err))))))

;; ====== CHECKING THE CODE ======

(defun agent-ui--read-forms (code)
  "CODE's top-level forms; an error saying where it doesn't read."
  (with-temp-buffer
    (insert code)
    (goto-char (point-min))
    (let ((read-circle nil)
          (forms nil))
      (condition-case err
          ;; Lisp's comments skipped (a plain buffer has none: a comment
          ;; after the last form was read as one, cut short).
          (with-syntax-table emacs-lisp-mode-syntax-table
            (while (progn (forward-comment (buffer-size)) (not (eobp)))
              (push (read (current-buffer)) forms)))
        (end-of-file
         (agent-ui--fail "define: the code ends inside a form (a parenthesis or quote missing?)"))
        (error (agent-ui--fail "define: the code doesn't read, at line %d: %s"
                               (line-number-at-pos) (cadr err))))
      (nreverse forms))))

(defun agent-ui--plain-strings (forms)
  "An error if FORMS hold a string with text properties.
Read from #(\"...\" ...): a display property's (when CONDITION ...) is
evaluated as the string is shown (a type's doc in the review's list and
preview), the agent's code run before the user keeps anything."
  (cl-labels ((walk (x)
                ;; A list's elements in a loop, not a recursion a long one
                ;; would exhaust.
                (while (consp x)
                  (walk (car x))
                  (setq x (cdr x)))
                (cond ((stringp x)
                       (when (or (text-properties-at 0 x) (next-property-change 0 x))
                         (agent-ui--fail "define: a string with text properties, %S: plain strings only (#(\"...\" ...) runs code as it's shown)"
                                         (truncate-string-to-width (substring-no-properties x) 40 nil nil "…"))))
                      ((vectorp x) (mapc #'walk x)))))
    (walk forms)))

(defun agent-ui--define-form (forms)
  "The form of FORMS defining a type or a handler, its first; or nil."
  (seq-find (lambda (f) (memq (car-safe f) '(agent-ui-define agent-ui-define-handler))) forms))

(defun agent-ui--forms-kind (forms)
  "What FORMS define: \"handler\", or \"type\"."
  (if (eq (car-safe (agent-ui--define-form forms)) 'agent-ui-define-handler) "handler" "type"))

(defun agent-ui-staged-kind (file)
  "What FILE, staged or kept, defines: \"handler\", or \"type\".
Read, nothing of it run; \"type\" for one that doesn't read."
  (agent-ui--forms-kind
   (ignore-error (agent-ui-error file-error)
     (agent-ui--read-forms (with-temp-buffer
                             (let ((coding-system-for-read 'utf-8))
                               (insert-file-contents file))
                             (buffer-string))))))

(defun agent-ui--check-forms (forms)
  "The type or the handler FORMS define, its name.
An error for a form its code mustn't have (see `agent-ui-stage'),
or a string with text properties (`agent-ui--plain-strings')."
  (agent-ui--plain-strings forms)
  (let* ((defines (seq-filter (lambda (f) (memq (car-safe f) '(agent-ui-define agent-ui-define-handler))) forms))
         (kind (agent-ui--forms-kind forms))
         (name (car-safe (cdr-safe (car defines)))))
    (unless (= (length defines) 1)
      (agent-ui--fail "define: the code must define one type (one agent-ui-define) or one handler (one agent-ui-define-handler), not %d"
                      (length defines)))
    (unless (and (symbolp name) (agent-ui--handler-name-p (symbol-name name)))
      (agent-ui--fail "define: a %s's name is a symbol of a-z, 0-9 and -, not %S" kind name))
    (when (and (equal kind "handler")
               (not (and (proper-list-p (car defines)) (= (length (car defines)) 4)
                         (stringp (nth 2 (car defines))))))
      (agent-ui--fail "define: a handler is (agent-ui-define-handler %s \"What it does.\" (lambda (value component) ...))" name))
    (let ((prefix (format "agent-ui-%s-" name)))
      (dolist (form forms)
        (pcase form
          (`(,(or 'agent-ui-define 'agent-ui-define-handler) . ,_))
          (`(require ',(and feature (pred symbolp)) . ,_)
           (unless (memq feature agent-ui-staging-requires)
             (agent-ui--fail "define: a %s may require only %s, not %s"
                             kind (mapconcat #'symbol-name agent-ui-staging-requires ", ") feature)))
          (`(,(and definer (pred (lambda (d) (memq d agent-ui--definers))))
             ,(and def (pred symbolp)) . ,_)
           (unless (or (eq definer 'declare-function)
                       (string-prefix-p prefix (symbol-name def)))
             (agent-ui--fail "define: %s is named %s: a %s's definitions are named %s..., after it"
                             definer def kind prefix)))
          (_ (agent-ui--fail "define: only definitions belong in a %s's code, not %s"
                             kind (truncate-string-to-width (format "%S" form) 60 nil nil "…"))))))
    name))

(defun agent-ui--check-name-free (name what)
  "Signal an error for WHAT (\"define\") if NAME is a type or a handler already.
Both are kept as NAME.el."
  ;; `agent-ui-types': a built-in type not loaded yet too.
  (when (memq name (agent-ui-types))
    (agent-ui--fail "%s: %s is a type already (built in or kept): name yours otherwise" what name))
  (agent-ui--require 'agent-ui-handler)
  (when (agent-ui-handler-p name)
    (agent-ui--fail "%s: %s is a handler already: name yours otherwise" what name)))

;; ====== COMPILING ======

(defun agent-ui--byte-compile (file &optional offset what)
  "Byte-compile FILE (nothing written, no log shown).
Its warnings, as strings, their lines OFFSET less (lines added before
the agent's code).
Signals `agent-ui-error' with its errors if it doesn't compile, led by WHAT
\(default \"define\")."
  (let* ((messages nil)
         (dest (make-temp-file "agent-ui-" nil ".elc"))
         (ok (let ((byte-compile-dest-file-function (lambda (_) dest))
                   (byte-compile-log-warning-function
                    (lambda (string position &optional _fill level)
                      (push (list (or level :warning)
                                  (format "%s%s"
                                          (if position
                                              (with-temp-buffer
                                                (insert-file-contents file)
                                                (format "line %d: " (- (line-number-at-pos
                                                                        (min (point-max) (max 1 position)))
                                                                       (or offset 0))))
                                            "")
                                          string))
                            messages)))
                   (inhibit-message t))
               (unwind-protect
                   (condition-case err
                       (byte-compile-file file)
                     (error (push (list :error (error-message-string err)) messages) nil))
                 (delete-file dest))))
         (messages (nreverse messages)))
    (unless (and ok (not (assq :error messages)))
      (agent-ui--fail "%s: it doesn't compile: %s" (or what "define")
                      (string-join (or (mapcar #'cadr (seq-filter (lambda (m) (eq (car m) :error)) messages))
                                       '("(no message)"))
                                   "; ")))
    (mapcar #'cadr messages)))

;; ====== STAGING ======

(defun agent-ui--staged-header (name kind)
  "The line put first in the file of the agent's NAME, a KIND (\"type\")."
  (format ";;; %s.el --- Agent UI %s %s, made by the agent -*- lexical-binding: t; -*-\n" name kind name))

(defun agent-ui--staged-text (name code &optional kind)
  "CODE, the agent's NAME, as its file holds it: lexical binding.
KIND: \"handler\", or \"type\" (the default)."
  (if (string-match-p "lexical-binding: *t" (car (split-string code "\n")))
      code
    (concat (agent-ui--staged-header name (or kind "type")) code)))

(defun agent-ui-stage (code &optional canvas)
  "Stage the component type, or the handler, CODE defines, for review.
CODE is read and checked (its forms, its name), never evaluated, and
written to `agent-ui-staging-directory': nothing of it is compiled, loaded
or run until the user keeps it (`agent-ui-keep').  One staged before under
the same name is replaced.  CANVAS: the canvas of the agent's session (a
name), told once it's reviewed.  Returns (:type NAME :file FILE :status
\"waiting\" :note TEXT), :handler instead of :type for a handler.  Signals
`agent-ui-error' if it's refused; then nothing of it stays."
  (let* ((forms (agent-ui--read-forms code))
         (name (agent-ui--check-forms forms))
         (kind (agent-ui--forms-kind forms))
         (handler (equal kind "handler")))
    (agent-ui--check-name-free name "define")
    (make-directory agent-ui-staging-directory t)
    (let ((file (expand-file-name (format "%s.el" name) agent-ui-staging-directory)))
      (let ((coding-system-for-write 'utf-8))
        (write-region (agent-ui--staged-text name code kind) nil file nil 'silent))
      (puthash name canvas agent-ui--staged-by)
      ;; Its review's list and the canvases' header: told by this hook.
      (agent-ui--require 'agent-ui-review)
      (agent-ui--run-hook agent-ui--staged-handlers 'agent-ui-staged-functions name)
      (list (if handler :handler :type) (symbol-name name) :file file :status "waiting"
            :note (concat "Waiting for the user's review: nothing of it runs before they keep it. "
                          (if handler
                              (concat "Kept, it's compiled and loaded, and you're told in your prompt (its warnings), "
                                      "or why it couldn't be; discarded, you're told too. "
                                      "A component naming it says it isn't defined until then.")
                            (concat "Kept, it's compiled, loaded and its example drawn, and you're told in your prompt "
                                    "(its drawing, its warnings), or why it couldn't be; discarded, you're told too. "
                                    "Don't show it until then.")))))))

;; ====== KEEPING, DISCARDING ======

(defun agent-ui--staged-file (name)
  "The file of the staged type NAME; an error if there is none."
  (let ((file (expand-file-name (format "%s.el" name) agent-ui-staging-directory)))
    (unless (file-exists-p file)
      (agent-ui--fail "no staged type %s" name))
    file))

(defun agent-ui-staged-bytes (name)
  "The staged type NAME's file, its bytes (a unibyte string), read once.
What's previewed and what's kept are these: its file may change between
two reads (the agent staging it again, or writing it)."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally (agent-ui--staged-file name))
    (buffer-string)))

(defun agent-ui-staged-hash (bytes)
  "The sha256 of a staged type's BYTES (`agent-ui-staged-bytes')."
  (secure-hash 'sha256 bytes))

(defun agent-ui--tell-reviewed (name text)
  "Tell the agent that made the type NAME what became of it: TEXT."
  (agent-ui--run-hook agent-ui--type-reviewed-handlers 'agent-ui-type-reviewed-functions name text (gethash name agent-ui--staged-by)))

(defun agent-ui--compile-staged (name file kind)
  "Compile the staged NAME, a KIND, from FILE: its warnings, by its own lines."
  (agent-ui--byte-compile file
                          (if (string-prefix-p (agent-ui--staged-header name kind)
                                               (with-temp-buffer
                                                 (insert-file-contents file nil 0 400)
                                                 (buffer-string)))
                              1 0)
                          "keep"))

(defun agent-ui--load-staged-handler (name file)
  "Compile and load the staged handler NAME from FILE, not called.
Its code runs: the user kept it.  Returns (:warnings LIST).  Signals
`agent-ui-error' if it doesn't compile or defines no handler NAME."
  (let ((warnings (agent-ui--compile-staged name file "handler")))
    (condition-case err
        (progn
          (load file nil t t)
          (unless (agent-ui-handler-p name)
            (agent-ui--fail "keep: loaded, it defined no handler %s" name))
          (list :warnings warnings))
      (error (agent-ui-undefine-handler name)
             (signal (car err) (cdr err))))))

(defun agent-ui--load-staged (name file)
  "Compile and load the staged type NAME from FILE, its example drawn.
Its code runs: the user kept it.  Returns (:warnings LIST :preview TEXT).
Signals `agent-ui-error' if it doesn't compile, defines no type NAME, has
no example or one that doesn't draw; then the type is undefined."
  (let ((warnings (agent-ui--compile-staged name file "type")))
    (condition-case err
        (progn
          (agent-ui-undefine name)
          (load file nil t t)
          (let ((type (gethash name agent-ui--types)))
            (unless type
              (agent-ui--fail "keep: loaded, it defined no type %s" name))
            (unless (agent-ui-type-example type)
              (agent-ui--fail "keep: %s has no :example (the user's preview, the agent's catalog)" name))
            (let ((preview (agent-ui-render (append (list :type (symbol-name name))
                                                    (agent-ui-type-example type))
                                            (agent-ui-context :width 80))))
              (when (eq (get-text-property (max 0 (1- (length preview))) 'face preview) 'agent-ui-error)
                (agent-ui--fail "keep: its example doesn't draw: %s" (substring-no-properties preview)))
              (list :warnings warnings :preview (substring-no-properties preview)))))
      (error (agent-ui-undefine name)
             (signal (car err) (cdr err))))))

(defun agent-ui-keep (name &optional hash)
  "Keep the staged type or handler NAME: the user's yes, its code first run.
Its file read once: HASH (the sha256 of what the user saw, its preview's:
`agent-ui-staged-hash'), its content must still be that, else an error
\(it changed since: staged again, written over).  Checked as `define'
checks it (only definitions, named after it: a file written into the
staging folder otherwise never was), then compiled, loaded, its example
drawn (`agent-ui--load-staged'; a handler has none, and isn't called:
`agent-ui--load-staged-handler'), from those bytes, which are what's kept,
in `agent-ui-kept-directory', loaded from there at each start.
The agent that made it told: its example's drawing and its warnings; if
it can't be kept, why (its file left for the review, an error signalled).
Returns (:file KEPT :warnings LIST :preview TEXT), a handler's without
its :preview."
  (let* ((staged (agent-ui--staged-file name))
         (bytes (agent-ui-staged-bytes name))
         (kind (agent-ui-staged-kind staged))
         (handler (equal kind "handler"))
         (kept (expand-file-name (format "%s.el" name) agent-ui-kept-directory))
         (copy nil))
    (when (and hash (not (equal hash (agent-ui-staged-hash bytes))))
      (agent-ui--fail "keep: %s changed since you saw it: see it again" name))
    (unwind-protect
        (let ((loaded (condition-case err
                          (progn
                            (let ((forms (agent-ui--read-forms (decode-coding-string bytes 'utf-8))))
                              (unless (eq (agent-ui--check-forms forms) name)
                                (agent-ui--fail "keep: its file defines another %s than %s" kind name))
                              ;; Of the bytes kept, not of the file read again.
                              (setq kind (agent-ui--forms-kind forms)
                                    handler (equal kind "handler")))
                            (agent-ui--check-name-free name "keep")
                            (setq copy (make-temp-file (format "agent-ui-%s-" name) nil ".el"))
                            (let ((coding-system-for-write 'no-conversion))
                              (write-region bytes nil copy nil 'silent))
                            (if handler
                                (agent-ui--load-staged-handler name copy)
                              (agent-ui--load-staged name copy)))
                        (error
                         (agent-ui--tell-reviewed
                          name (format "Agent UI: the user tried to keep your %s %s, but %s. Fix it and define it again."
                                       kind name (agent-ui-error-message err)))
                         (signal (car err) (cdr err))))))
          (make-directory agent-ui-kept-directory t)
          (let ((coding-system-for-write 'no-conversion))
            (write-region bytes nil kept nil 'silent))
          (delete-file staged)
          (unless handler
            (setf (agent-ui-type-file (agent-ui-type name)) kept))
          (run-hook-with-args 'agent-ui-kept-functions name kept)
          (agent-ui--tell-reviewed
           name (format "Agent UI: the user kept your %s %s: %s%s" kind name
                        (if handler
                            (format "it's loaded, a slider or an action naming it (\"handler\": \"%s\") calls it now." name)
                          (format "it's loaded, you can show it now. Its example drawn:\n%s" (plist-get loaded :preview)))
                        (if (plist-get loaded :warnings)
                            (concat "\nIts warnings:\n" (string-join (plist-get loaded :warnings) "\n"))
                          "")))
          (remhash name agent-ui--staged-by)
          (append (list :file kept) loaded))
      (when copy (ignore-error file-error (delete-file copy))))))

(defun agent-ui-discard (name)
  "Discard the staged type or handler NAME: its file deleted, its agent told."
  (let* ((file (agent-ui--staged-file name))
         (kind (agent-ui-staged-kind file)))
    (delete-file file)
    (agent-ui--tell-reviewed name (format "Agent UI: the user discarded your %s %s." kind name)))
  (remhash name agent-ui--staged-by)
  name)

(provide 'agent-ui-staging)

;;; agent-ui-staging.el ends here
