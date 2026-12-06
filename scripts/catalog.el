;;; catalog.el --- Write agent-ui-catalog.el from the types  -*- lexical-binding: t -*-

;; `make catalog': the built-in types' entries in the catalog (their
;; documentation, properties, examples), as `agent-ui-catalog' makes them
;; once each type's file is loaded, written to agent-ui-catalog.el, for
;; `agent-ui-catalog' to give without loading them (a session's start).  A
;; test checks it against the types (agent-ui-core-tests.el).

(require 'agent-ui)
(require 'agent-ui-components)
(require 'pp)
(setq-default indent-tabs-mode nil)

(defun agent-ui-catalog-script-built-in ()
  "The built-in types' names, as agent-ui-components.el autoloads them."
  (sort (cl-loop for (name . feature) in agent-ui--type-features
                 when (eq feature (intern (format "agent-ui-%s" name)))
                 collect name)
        (lambda (a b) (string< (symbol-name a) (symbol-name b)))))

(defun agent-ui-catalog-script-entries ()
  "The built-in types' entries, each type's file loaded: ((NAME . ENTRY)...)."
  (mapcar (lambda (name) (cons name (agent-ui-catalog-entry name (agent-ui-type name))))
          (agent-ui-catalog-script-built-in)))

(defun agent-ui-catalog-script-text (entries)
  "The text of agent-ui-catalog.el, holding ENTRIES."
  (let ((print-length nil) (print-level nil) (print-escape-newlines nil))
    (concat
     ";;; agent-ui-catalog.el --- The built-in types, for the agent  -*- lexical-binding: t; -*-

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

;; The built-in component types' entries in the catalog (`agent-ui-catalog'):
;; what the agent reads of each, so that the catalog is given without loading
;; their files (each session's start asks for it).  Made by `make catalog'
;; (scripts/catalog.el) from the types' definitions; a test checks it against
;; them.  Don't edit it: change a type, then run `make catalog'.

;;; Code:

(defconst agent-ui-catalog-built-in
  '"
     (string-trim-right (pp-to-string entries))
     "
  \"The built-in types' entries in the catalog, by name: ((NAME . ENTRY)...).
Each ENTRY as `agent-ui-catalog-entry' makes it, its type's file loaded.\")

(provide 'agent-ui-catalog)

;;; agent-ui-catalog.el ends here
")))

(when noninteractive
  (let ((file (expand-file-name "../agent-ui-catalog.el" (file-name-directory load-file-name))))
    (with-temp-file file
      (insert (agent-ui-catalog-script-text (agent-ui-catalog-script-entries))))
    (princ (format "Wrote %s\n" file))))

;;; catalog.el ends here
