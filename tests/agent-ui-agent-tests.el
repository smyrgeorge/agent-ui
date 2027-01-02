;;; agent-ui-agent-tests.el --- Tests for Agent UI: agent  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-agent.el: agent-shell's sessions and their canvases. The
;; agent started with AGENT_UI_SESSION; a request finding its session by it,
;; else by its directory; the canvas named after the session, killed with it.
;; No agent runs: sessions are buffers the tests make.

;;; Code:

(require 'agent-ui-test-helper)
(require 'agent-ui-handler)

(require 'agent-shell)
;; agent-shell-elicitation.el's, in agent-shell's older versions: special.
(defvar agent-shell-elicitation--experimental-feature-enabled)

;; ====== HELPERS ======

(defvar agent-ui-test-aua-sessions nil "The sessions `agent-ui--sessions' gives, most recent first.")

(defmacro agent-ui-test-aua (&rest body)
  "BODY with no window shown and only `agent-ui-test-aua-sessions' as agent-shell's
sessions (each's directory its `default-directory'); the buffers it makes,
killed after."
  (declare (indent 0))
  `(let ((agent-ui-display-function #'ignore)
         (agent-ui-test-aua-sessions nil)
         (before (buffer-list)))
     (cl-letf (((symbol-function 'agent-ui--sessions) (lambda () agent-ui-test-aua-sessions))
               ((symbol-function 'agent-shell-cwd) (lambda () default-directory)))
       (unwind-protect (progn ,@body)
         (dolist (b (buffer-list))
           (unless (memq b before) (kill-buffer b)))))))

(defun agent-ui-test-aua-session (name dir)
  "A session's buffer NAME working in DIR, the most recent."
  (let ((buffer (generate-new-buffer name)))
    (with-current-buffer buffer (setq default-directory (file-name-as-directory dir)))
    (push buffer agent-ui-test-aua-sessions)
    buffer))

(defun agent-ui-test-aua-shell (session)
  "SESSION as an agent-shell buffer set up: its mode, shell-maker's config.
Whether it's busy is then asked (`agent-ui--session-busy-p'), not taken
as no."
  (with-current-buffer session
    (setq major-mode 'agent-shell-mode)
    (setq-local shell-maker--config t))
  session)

;; ====== THE AGENT'S ENVIRONMENT ======

(ert-deftest agent-ui-agent/the-session-in-the-agents-environment ()
  (agent-ui-test-aua
    (should (advice-member-p #'agent-ui--client-environment-a 'agent-shell--make-acp-client))
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/"))
           (client (agent-shell--make-acp-client :command "true"
                                                 :environment-variables '("A=1")
                                                 :context-buffer session)))
      (should (equal (map-elt client :environment-variables)
                     '("AGENT_UI_SESSION=Claude Agent @ proj" "A=1")))
      ;; Its name kept: renamed, and through a change of major mode.
      (with-current-buffer session
        (rename-buffer "Renamed")
        (fundamental-mode)
        (should (equal agent-ui-session "Claude Agent @ proj")))
      (should (equal (map-elt (agent-shell--make-acp-client :command "true" :context-buffer session)
                              :environment-variables)
                     '("AGENT_UI_SESSION=Claude Agent @ proj"))))
    ;; No session buffer: nothing added.
    (should (equal (map-elt (agent-shell--make-acp-client :command "true"
                                                          :environment-variables '("A=1"))
                            :environment-variables)
                   '("A=1")))))

;; Renamed, or restarted (its client made before its buffer is renamed back),
;; a session leaves its buffer's name to another: two agents with one
;; name would share a canvas, their answers crossed.
(ert-deftest agent-ui-agent/no-two-sessions-with-one-name ()
  "A session given a name another live session has: its own, <2>
(doom-ht6.125).  Each is found by its name, before the directory they share."
  (agent-ui-test-aua
    (let ((a (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/proj/")))
      (should (equal (agent-ui-session-name a) "Claude Agent @ proj"))
      (with-current-buffer a (rename-buffer "Renamed"))
      (let* ((b (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/proj/"))
             (c (agent-ui-test-aua-session "Claude Agent @ proj<2>" "/tmp/proj/")))
        (should (equal (agent-ui-session-name b) "Claude Agent @ proj<2>"))
        (should (equal (agent-ui-session-name c) "Claude Agent @ proj<3>"))
        (should (equal (map-elt (agent-shell--make-acp-client :command "true" :context-buffer b)
                                :environment-variables)
                       '("AGENT_UI_SESSION=Claude Agent @ proj<2>")))
        ;; Each found by its own, whatever the directory.
        (should (eq (agent-ui--session-buffer "Claude Agent @ proj" "/tmp/proj/") a))
        (should (eq (agent-ui--session-buffer "Claude Agent @ proj<2>" nil) b))
        ;; A's gone: its name free again (B's buffer renamed: the name too).
        (setq agent-ui-test-aua-sessions (delq a agent-ui-test-aua-sessions))
        (kill-buffer a)
        (with-current-buffer b (rename-buffer "B"))
        (let ((d (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/proj/")))
          (should (equal (agent-ui-session-name d) "Claude Agent @ proj")))))))

;; ====== FINDING THE SESSION ======

(ert-deftest agent-ui-agent/the-session-by-directory ()
  (agent-ui-test-aua
    (let* ((root (agent-ui-test-aua-session "root" "/tmp/proj/"))
           (deep (agent-ui-test-aua-session "deep" "/tmp/proj/sub/"))
           (other (agent-ui-test-aua-session "other" "/tmp/elsewhere/")))
      (ignore other)
      ;; The deepest working at or above it.
      (should (eq (agent-ui--session-buffer nil "/tmp/proj/sub/dir") deep))
      (should (eq (agent-ui--session-buffer nil "/tmp/proj/sub") deep))
      (should (eq (agent-ui--session-buffer nil "/tmp/proj/lib") root))
      (should (eq (agent-ui--session-buffer nil "/tmp/proj") root))
      (should-not (agent-ui--session-buffer nil "/tmp/pro"))
      (should-not (agent-ui--session-buffer nil nil))
      ;; Two as deep: the most recently used.
      (let ((recent (agent-ui-test-aua-session "recent" "/tmp/proj/")))
        (should (eq (agent-ui--session-buffer nil "/tmp/proj/lib") recent)))
      ;; A name no session has: by its directory.
      (should (eq (agent-ui--session-buffer "gone" "/tmp/proj/sub") deep)))))

;; ====== THE SESSION'S CANVAS ======

(ert-deftest agent-ui-agent/the-sessions-canvas ()
  "A request's canvas: its session's, by name or directory, else the default.
Made by the first component shown, tied to its session, killed with it."
  (agent-ui-test-aua
    (should (eq agent-ui-canvas-function #'agent-ui-session-canvas))
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/proj/"))
           (name (agent-ui-session-canvas nil "/tmp/proj/src")))
      ;; Its name, the session's; no canvas made just for asking.
      (should (equal name "Claude Agent @ proj"))
      (should (equal (agent-ui-session-canvas "Claude Agent @ proj" nil) name))
      (should-not (get-buffer "Agent UI: Claude Agent @ proj"))
      ;; Of no session: the default.
      (should (equal (agent-ui-session-canvas nil "/elsewhere/") agent-ui-default-canvas))
      (should (equal (agent-ui-session-canvas "" nil) agent-ui-default-canvas))
      ;; Made by the first component shown: tied to its session.
      (agent-ui-show '(:id "a" :type "text" :text "x") :canvas name)
      (let ((canvas (get-buffer "Agent UI: Claude Agent @ proj")))
        (should (eq (buffer-local-value 'agent-ui--session-buffer canvas) session))
        ;; Asked from code of its own (a package keeping its canvases).
        (should (eq (agent-ui-canvas-session canvas) session))
        (should-not (agent-ui-canvas-session (get-buffer-create "*scratch*")))
        ;; Killed with its session.
        (kill-buffer session)
        (should-not (buffer-live-p canvas))))))

(defun agent-ui-test-agent--insert-permission-button (label action drawn)
  "Insert a permission button LABEL running ACTION, DRAWN as an agent-shell does.
`installed': by the one the tests run with.  `kind': by those whose buttons'
`button' property is `permission'.  `button.el': by those since, where it's
a value of each button's own."
  (if (eq drawn 'installed)
      (insert (agent-shell--make-permission-button :text label :help label :action action
                                                   :navigatable t :option label))
    (let ((map (make-sparse-keymap))
          (start (point)))
      (define-key map (kbd "RET") action)
      (insert (propertize (format "[ %s ]" label)
                          'button (if (eq drawn 'kind) 'permission (list t))
                          'keymap map))
      ;; Its mark: on one character, not the whole button.
      (put-text-property (+ start 3) (+ start 4) 'agent-shell-permission-button t)))
  (insert " "))

(ert-deftest agent-ui-agent/its-permission-buttons ()
  "The latest row of permission buttons agent-shell drew in a session: their
labels, each pressed as RET on it does; none of a label: nil.  As each
version of agent-shell draws them; another button of its, no permission."
  (dolist (drawn '(installed kind button.el))
    (with-temp-buffer
      (let ((pressed nil))
        (cl-flet ((button (label)
                    (agent-ui-test-agent--insert-permission-button
                     label (lambda () (interactive) (push (cons label (point)) pressed)) drawn)))
          (insert "An old request\n")
          (button "Allow")
          (insert "\nA tool wants to run: ls\n")
          (let ((start (point)))
            (button "Allow")
            (button "Always allow")
            (button "Reject")
            (insert "\nIt failed ")
            (insert (propertize "[ Details ]" 'button (list t) 'keymap (make-sparse-keymap)) "\n")
            (should (equal (mapcar #'car (agent-ui-permission-buttons (current-buffer)))
                           '("Allow" "Always allow" "Reject")))
            (should (agent-ui-press-permission (current-buffer) "Reject"))
            (should (equal (car (car pressed)) "Reject"))
            (should (> (cdr (car pressed)) start))
            (should-not (agent-ui-press-permission (current-buffer) "Deny"))))))))

(ert-deftest agent-ui-agent/a-tool-call-s-permission-buttons ()
  "Several requests waiting, a row each in any order: a tool call's own row
read and pressed; one that asks nothing, or whose id only ends alike: none."
  (dolist (order '(("t1" "t2" "x-permission-t1") ("x-permission-t1" "t2" "t1")))
    (with-temp-buffer
      (let ((pressed nil))
        (dolist (id order)
          (let ((start (point)))
            (insert "A tool wants to run\n")
            (dolist (label '("Allow" "Reject"))
              (agent-ui-test-agent--insert-permission-button
               label (lambda () (interactive) (push (cons id label) pressed)) 'installed))
            (insert "\n")
            (put-text-property start (point) 'agent-shell-ui-state
                               (list (cons :qualified-id (format "3-permission-%s" id))))
            (insert "\n")))
        (dolist (id order)
          (should (equal (mapcar #'car (agent-ui-permission-buttons (current-buffer) id)) '("Allow" "Reject")))
          (should (agent-ui-press-permission (current-buffer) "Allow" id))
          (should (equal (car pressed) (cons id "Allow"))))
        (should (= (length pressed) 3))
        (should-not (agent-ui-permission-buttons (current-buffer) "t3"))
        (should-not (agent-ui-press-permission (current-buffer) "Allow" "t3"))
        (should (= (length pressed) 3))
        ;; None named: the latest.
        (should (agent-ui-press-permission (current-buffer) "Reject"))
        (should (equal (car pressed) (cons (car (last order)) "Reject")))))))

(ert-deftest agent-ui-agent/the-sessions-other-canvases ()
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/proj/"))
           (other (agent-ui-test-aua-session "Claude Agent @ proj / x" "/tmp/x/")))
      ;; Named as their agents start.
      (mapc #'agent-ui-session-name (list session other))
      (agent-ui-show '(:id "a" :type "text" :text "x") :canvas "Claude Agent @ proj")
      (agent-ui-show '(:id "a" :type "text" :text "y") :canvas "Claude Agent @ proj / tests")
      (let ((main (get-buffer "Agent UI: Claude Agent @ proj"))
            (tests (get-buffer "Agent UI: Claude Agent @ proj / tests")))
        ;; Tied to its session, its own name known.
        (should (eq (buffer-local-value 'agent-ui--session-buffer tests) session))
        (should (equal (buffer-local-value 'agent-ui--canvas-part tests) "tests"))
        (should-not (buffer-local-value 'agent-ui--canvas-part main))
        ;; Asked from code of its own (a package laying its canvases out).
        (should (equal (agent-ui-canvas-name tests) "Claude Agent @ proj / tests"))
        (should (equal (agent-ui-canvas-name main) "Claude Agent @ proj"))
        (should (equal (agent-ui-canvas-part tests) "tests"))
        (should-not (agent-ui-canvas-part main))
        (should-not (agent-ui-canvas-name (get-buffer-create "*scratch*")))
        (should (equal (sort (mapcar #'buffer-name (agent-ui-session-canvases session)) #'string<)
                       '("Agent UI: Claude Agent @ proj" "Agent UI: Claude Agent @ proj / tests")))
        ;; A session whose name looks like another's canvas: its own.
        (agent-ui-show '(:id "a" :type "text" :text "z") :canvas "Claude Agent @ proj / x")
        (should (eq (buffer-local-value 'agent-ui--session-buffer
                                        (get-buffer "Agent UI: Claude Agent @ proj / x"))
                    other))
        ;; All killed with their session.
        (kill-buffer session)
        (should-not (buffer-live-p main))
        (should-not (buffer-live-p tests))
        (should (get-buffer "Agent UI: Claude Agent @ proj / x"))))))

(ert-deftest agent-ui-agent/a-canvas-another-session-took-kept ()
  (agent-ui-test-aua
    ;; Two sessions named alike in turn: killing the first leaves the
    ;; second's canvas.
    (let* ((first (agent-ui-test-aua-session "S" "/tmp/a/"))
           (name (agent-ui-session-canvas nil "/tmp/a/"))
           (canvas (agent-ui-canvas name)))
      (with-current-buffer canvas (setq agent-ui--session-buffer (generate-new-buffer "other")))
      (kill-buffer first)
      (should (buffer-live-p canvas)))))

;; ====== WHAT THE AGENT IS TOLD ======



(defun agent-ui-test-aua-skill ()
  "The skill's text, all of it: SKILL.md and its references."
  (agent-ui-test-agent-ui-skill))

(defconst agent-ui-test-aua-skill-budget (* 12 1024)
  "The most SKILL.md may weigh, in bytes: read whole by each agent using
the canvas, what's needed only at times goes into its references.")

(ert-deftest agent-ui-agent/the-skill ()
  (let ((skill (agent-ui-test-aua-skill))
        (core (agent-ui-test-agent-ui-skill "SKILL.md")))
    (should (string-prefix-p "---\nname: agent-ui\ndescription: >-\n" core))
    ;; Each type has its section, in SKILL.md or a reference; each section a
    ;; type, once.
    (should (equal (let ((pos 0) names)
                     (while (string-match "^### `\\([a-z-]+\\)`$" skill pos)
                       (push (intern (match-string 1 skill)) names)
                       (setq pos (match-end 0)))
                     (sort names (lambda (a b) (string< (symbol-name a) (symbol-name b)))))
                   (agent-ui-types)))
    ;; Plans: shown without being asked (doom-nwj.20); a project's issues
    ;; not, nor picked from a board (doom-ht6.29).
    (should (string-search "**Plans, always, without being asked:**" core))
    (should-not (string-search "`issues`" skill))
    (should-not (string-match-p "issues' ids\\|files, issues" skill))
    ;; Work items one by one: progress, updated after each (doom-ht6.31).
    (should (string-search "**Work items one by one** (bugs, an epic's tickets): `max` their count" core))
    (should (string-search "`started` (a timestamp, or seconds ago)" core))
    ;; Information goes on the canvas; questions too, beyond a quick one
    ;; (doom-ht6.28).
    (should (string-search "**Information goes here:**" core))
    (should (string-search "Only a quick question (2 to 4\n  short options, nothing to show or compare): AskUserQuestion"
                           core))
    (should-not (string-search "**No:** what you'd say once" core))
    ;; Each operation it names, the command's, in the core.
    (dolist (op agent-ui-operations)
      (should (string-match-p (concat "^agent-ui " op "\\b") core)))))

(ert-deftest agent-ui-agent/the-skill-loaded-as-needed ()
  "SKILL.md, read whole, kept small: every type named in its catalog, the
rest in references it points to, each read when the task needs it
(doom-9sf)."
  (let* ((dir (file-name-directory agent-ui-skill))
         (core (agent-ui-test-agent-ui-skill "SKILL.md"))
         (catalog (progn (string-match "^## The types\n\\(\\(?:.\\|\n\\)*?\\)\n### " core)
                         (match-string 1 core)))
         (references (directory-files (expand-file-name "references/" dir) nil "\\.md\\'")))
    (should (< (file-attribute-size (file-attributes agent-ui-skill)) agent-ui-test-aua-skill-budget))
    ;; Every type in the catalog.
    (dolist (type (agent-ui-types))
      (should (string-search (format "`%s`" type) catalog)))
    ;; Every reference linked from what to read when; every link a file.
    (should (equal references '("asking.md" "bugs.md" "content.md" "custom-types.md" "dashboards.md" "data.md" "sources.md")))
    (let ((guide (substring core (string-search "## What to read when" core))))
      (dolist (file references)
        (should (string-search (format "(references/%s)" file) guide))))
    (let ((pos 0))
      (while (string-match "](references/\\([^)#]+\\))" core pos)
        (should (file-exists-p (expand-file-name (concat "references/" (match-string 1 core)) dir)))
        (setq pos (match-end 0))))
    ;; Each reference says where it belongs, and links to files there.
    (dolist (file references)
      (let ((text (agent-ui-test-agent-ui-skill (concat "references/" file)))
            (pos 0))
        (should (string-match-p "\\`# " text))
        (should (string-search "read [SKILL.md](../SKILL.md) first" text))
        (while (string-match "](\\([a-z-]+\\.md\\))" text pos)
          (should (file-exists-p (expand-file-name (concat "references/" (match-string 1 text)) dir)))
          (setq pos (match-end 0)))))))

(ert-deftest agent-ui-agent/the-skills-examples-right ()
  "Each `agent-ui show/update/append ... '{...}'' in the skill: its JSON is
right, and does what it says on a canvas, in order."
  (agent-ui-test-aua
    (let ((agent-ui-default-canvas (make-temp-name "skill-"))
          (agent-ui-handler--registry (make-hash-table :test #'equal))
          (skill (agent-ui-test-aua-skill))
          (pos 0)
          (count 0))
      ;; The handler its examples name, the user having kept it.
      (agent-ui-define-handler knot-spin "Spin." #'ignore)
      ;; A question's on a canvas of its own (--canvas ask): all on this one here.
      (while (string-match "^agent-ui \\(show\\|update\\|append\\)\\(?: --canvas [a-z]+\\)? \\(?:\\([a-z]+\\) \\)?'\\({.*}\\)'$"
                           skill pos)
        (let ((op (match-string 1 skill))
              (id (match-string 2 skill))
              (json (agent-ui-parse-json (match-string 3 skill))))
          (setq pos (match-end 0))
          (cl-incf count)
          (pcase op
            ("show" (should (agent-ui-show json)))
            ("update" (should (agent-ui-update id json)))
            ("append" (should (agent-ui-append id json))))))
      (should (>= count 12))
      ;; Drawn without an error.
      (with-current-buffer (agent-ui-canvas)
        (agent-ui--flush)
        (should-not (string-search "⚠" (buffer-string)))))))

;; ====== A TYPE IT MADE, REVIEWED ======

(ert-deftest agent-ui-agent/told-what-became-of-its-type ()
  "A type the agent made, reviewed by the user: what became of it put into
the prompt of the session that made it, sent; none: nothing (doom-ht6.127)."
  (agent-ui-test-aua
    (should (memq 'agent-ui--tell-type-reviewed agent-ui--type-reviewed-handlers))
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ proj" "/tmp/proj/"))
           (name (agent-ui-session-name session))
           (inserted nil))
      (cl-letf (((symbol-function 'agent-shell-insert) (lambda (&rest args) (push args inserted))))
        (agent-ui--tell-type-reviewed 'dial "Agent UI: the user kept your type dial." name)
        ;; Its window not selected: the user is in the review.
        (should (equal inserted (list (list :text "Agent UI: the user kept your type dial."
                                            :submit t :shell-buffer session :no-focus t))))
        (agent-ui--tell-type-reviewed 'dial "gone" "No such session")
        (agent-ui--tell-type-reviewed 'dial "none" nil)
        (should (= (length inserted) 1))))))

;; ====== ACTIONS ======

(ert-deftest agent-ui-agent/an-action-into-the-sessions-prompt ()
  "An action's prompt goes to its canvas's session; a canvas named after no
session is tied to none, and says so."
  (agent-ui-test-aua
    (should (eq agent-ui-action-function #'agent-ui--act))
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ act" "/tmp/act/"))
           (name (agent-ui-session-name session))
           (inserted nil))
      (agent-ui-show '(:id "t" :type "text" :text "2 failed"
                       :actions ((:label "Retry" :prompt "Run the 2 failing tests again" :submit t)))
                     :canvas name)
      ;; Wrong actions: refused with the component.
      (should (string-match-p "action 1's prompt"
                              (agent-ui-error-message
                               (should-error (agent-ui-show '(:id "u" :type "text" :text "x" :actions ((:label "a")))
                                                            :canvas name)
                                             :type 'agent-ui-error))))
      (cl-letf (((symbol-function 'agent-shell-insert) (lambda (&rest args) (push args inserted))))
        (with-current-buffer (agent-ui-canvas-buffer-name name)
          (agent-ui--flush)
          (goto-char (point-min))
          (search-forward "⏵ Retry")
          (goto-char (match-beginning 0))
          (agent-ui-button-press)))
      (should (equal (car inserted) (list :text "Run the 2 failing tests again" :submit t :shell-buffer session)))
      ;; A canvas of no session: said.
      (let ((agent-ui-default-canvas (make-temp-name "lonely-")))
        (agent-ui-show '(:id "t" :type "text" :text "x" :actions ((:label "Go" :prompt "go"))))
        (with-current-buffer (agent-ui-canvas)
          (goto-char (point-min))
          (search-forward "⏵ Go")
          (goto-char (match-beginning 0))
          (should (string-match-p "no agent-shell session"
                                  (cadr (should-error (agent-ui-button-press) :type 'user-error)))))))))


;; doom-ht6.160
(ert-deftest agent-ui-agent/a-buttons-prompt-where-the-user-types ()
  "A button's prompt, not sent, its session shown, its prompt live: at its
window's cursor, a newline after it, the cursor after that, its window
selected; on a line of its own after text on the cursor's line; the cursor
above the prompt's input, at its end. agent-shell's put it at the end after
a blank line, the cursor left where it was. Not shown: agent-shell's."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-shell (agent-ui-test-aua-session "Claude Agent @ cursor" "/tmp/cursor/")))
           (name (agent-ui-session-name session))
           (start (with-current-buffer session (insert "Claude> ") (point-max)))
           (typed (lambda () (with-current-buffer session (buffer-substring-no-properties start (point-max)))))
           inserted)
      (agent-ui-show '(:id "idea" :type "markdown" :markdown "x"
                       :actions ((:label "Comment" :prompt "On the idea x (X): ")))
                     :canvas name)
      (cl-letf (((symbol-function 'shell-maker-busy) #'ignore)
                ((symbol-function 'agent-shell--prompt-input-start) (lambda () start))
                ((symbol-function 'agent-shell-insert) (lambda (&rest args) (push args inserted))))
        (save-window-excursion
          (delete-other-windows)
          (let* ((shell (selected-window))
                 (other (split-window))
                 (canvas (get-buffer (agent-ui-canvas-buffer-name name)))
                 (press (lambda (cursor)
                          (set-window-point shell cursor)
                          (select-window other)
                          (agent-ui-test-aua-press canvas "⏵ Comment"))))
            (set-window-buffer shell session)
            (set-window-buffer other canvas)
            ;; An empty prompt: there, a newline after, the cursor past it,
            ;; in the session's window.
            (funcall press start)
            (should (equal (funcall typed) "On the idea x (X):\n"))
            (should (eq (selected-window) shell))
            (should (= (window-point shell) (with-current-buffer session (point-max))))
            ;; After text on the cursor's line: on a line of its own.
            (with-current-buffer session (goto-char (point-max)) (insert "I think"))
            (funcall press (with-current-buffer session (point-max)))
            (should (equal (funcall typed) "On the idea x (X):\nI think\nOn the idea x (X):\n"))
            ;; In the middle of the input: there.
            (funcall press (+ start (length "On the idea x (X):\n")))
            (should (equal (funcall typed)
                           "On the idea x (X):\nOn the idea x (X):\nI think\nOn the idea x (X):\n"))
            ;; The cursor above the input (in the conversation): at its end.
            (funcall press 1)
            (should (string-suffix-p "On the idea x (X):\nOn the idea x (X):\n" (funcall typed)))
            (should (= (window-point shell) (with-current-buffer session (point-max))))
            (should-not inserted)
            ;; The session in no window: agent-shell's, as before.
            (set-window-buffer shell (get-buffer-create " other"))
            (select-window other)
            (agent-ui-test-aua-press canvas "⏵ Comment")
            (should (equal inserted (list (list :text "On the idea x (X): " :submit nil :shell-buffer session))))))))))

(ert-deftest agent-ui-agent/a-live-slider-sends-without-the-focus ()
  "A live slider's value, sent from a timer once its knob rests: into its
session's prompt with no focus (agent-shell neither selects nor shows its
window: the user typing elsewhere keeps their window, doom-ht6.128); a
button pressed: as before."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ live" "/tmp/live/"))
           (name (agent-ui-session-name session))
           (agent-ui-slider-live-delay 0.05)
           (inserted nil))
      (agent-ui-show '(:id "th" :type "slider" :min 0 :max 10 :value 5 :live t) :canvas name)
      (cl-letf (((symbol-function 'agent-shell-insert) (lambda (&rest args) (push args inserted))))
        (with-current-buffer (agent-ui-canvas-buffer-name name)
          (agent-ui--flush)
          (goto-char (point-min))
          (search-forward "●")
          (agent-ui-slider-right))
        (let ((end (+ (float-time) 0.5)))
          (while (and (not inserted) (< (float-time) end)) (accept-process-output nil 0.02))))
      (should (equal (car inserted) (list :text "Slider th (value) set to 6" :submit t :shell-buffer session
                                          :no-focus t))))))

(defun agent-ui-test-aua-press (canvas label)
  "The button LABEL in CANVAS's buffer, pressed."
  (with-current-buffer canvas
    (agent-ui--flush)
    (goto-char (point-min))
    (search-forward label)
    (goto-char (match-beginning 0))
    (agent-ui-button-press)))

(ert-deftest agent-ui-agent/an-answer-sent-its-question-answered ()
  "agent-shell, inserting an answer, selects its session's window, its
buffer current then: the question is answered still, in its canvas (it was
left asking, its buttons there, the mode line's mark on), the session's
buffer still where agent-shell put it (doom-vb9)."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ answer" "/tmp/answer/"))
           (name (agent-ui-session-name session))
           (canvas (agent-ui-canvas-buffer-name name))
           (sent nil))
      (agent-ui-show '(:id "plan" :type "steps" :approve t :steps ("Reproduce it" "Fix it")) :canvas name)
      (agent-ui-show '(:id "push" :type "confirm" :question "Push?") :canvas name)
      (cl-letf (((symbol-function 'agent-shell-insert)
                 (lambda (&rest args)
                   (push (plist-get args :text) sent)
                   ;; As agent-shell--display-buffer's select-window does.
                   (set-buffer (plist-get args :shell-buffer)))))
        (agent-ui-test-aua-press canvas "⏵ Approve")
        (agent-ui-test-aua-press canvas "⏵ Proceed"))
      (should (equal (reverse sent)
                     '("Answer to steps plan (Go ahead with this plan?): approved: 1. Reproduce it; 2. Fix it"
                       "Answer to confirm push (Push?): proceed")))
      (should (equal (plist-get (agent-ui-get "plan" :canvas name) :answered) "approved"))
      (should (equal (plist-get (agent-ui-get "push" :canvas name) :answered) "proceed"))
      (should-not (agent-ui-ask-waiting-p (agent-ui-get "plan" :canvas name)))
      (should-not (agent-ui-ask-waiting-p (agent-ui-get "push" :canvas name)))
      (with-current-buffer canvas
        (agent-ui--flush)
        (should-not (string-search "⏵ Approve" (buffer-string)))
        (should (string-search "✓ Approved" (buffer-string)))))))

(ert-deftest agent-ui-agent/an-action-while-the-agent-works ()
  "While the session's prompt takes no text (its agent working): a button
sending its prompt queues it; one putting it into the prompt offers it,
changed or not, to queue. Never agent-shell's \"Busy, try later\"."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-shell (agent-ui-test-aua-session "Claude Agent @ busy" "/tmp/busy/")))
           (name (agent-ui-session-name session))
           (busy t) inserted queued offered)
      (agent-ui-show '(:id "t" :type "text" :text "2 failed"
                       :actions ((:label "Retry" :prompt "Run them again" :submit t)
                                 (:label "Fix" :prompt "Fix the 2 failing tests")))
                     :canvas name)
      (cl-letf (((symbol-function 'shell-maker-busy) (lambda () busy))
                ((symbol-function 'agent-shell--prompt-input-start) #'ignore)
                ((symbol-function 'agent-shell-insert)
                 (lambda (&rest _) (if busy (user-error "Busy, try later") (push 'inserted inserted))))
                ((symbol-function 'agent-shell-prompt-queue)
                 (lambda (prompt) (push (list prompt (current-buffer)) queued)))
                ((symbol-function 'agent-shell--prompt-queue-read)
                 (lambda (&rest args) (push args offered) "Fix the 2 failing tests, the parser's first")))
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name name))))
          ;; Sent: queued as it is, in its session.
          (agent-ui-test-aua-press canvas "⏵ Retry")
          (should (equal queued (list (list "Run them again" session))))
          ;; Into the prompt: offered to queue, as changed.
          (agent-ui-test-aua-press canvas "⏵ Fix")
          (should (equal offered '((:initial "Fix the 2 failing tests"))))
          (should (equal (car queued) (list "Fix the 2 failing tests, the parser's first" session)))
          (should-not inserted)
          ;; Done working: into the prompt again.
          (setq busy nil)
          (agent-ui-test-aua-press canvas "⏵ Fix")
          (should (equal inserted '(inserted)))
          (should (= (length queued) 2)))))))

(ert-deftest agent-ui-agent/an-answer-while-the-agent-works-its-prompt-live ()
  "An Answer pressed while the session's agent works (its turn kept running
by its sub-agents), its prompt kept live meanwhile (taking text): queued,
sent once the agent's done, said so. It was sent, agent-shell said \"Busy,
try later\", the answer neither sent nor queued (doom-nw7). A button putting
its text into the prompt: there, as the prompt takes it."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-shell (agent-ui-test-aua-session "Claude Agent @ working" "/tmp/working/")))
           (name (agent-ui-session-name session))
           (ask (agent-ui-sub-canvas name "ask"))
           (agent-ui-focus-questions nil)
           (agent-ui-close-answered nil)
           inserted queued said)
      (agent-ui-show '(:id "ways" :type "compare" :question "Which reads better?"
                       :options ((:label "A: a loop" :component (:type "text" :text "for x in xs: total += x"))
                                 (:label "B: sum" :component (:type "text" :text "total = sum(xs)"))))
                     :canvas ask)
      (agent-ui-show '(:id "t" :type "text" :text "2 failed"
                       :actions ((:label "Fix" :prompt "Fix the 2 failing tests")))
                     :canvas name)
      (cl-letf (((symbol-function 'shell-maker-busy) #'always)
                ;; Its prompt kept live: what's typed there goes at its end.
                ((symbol-function 'agent-shell--prompt-input-start) (lambda () (point-max)))
                ;; As agent-shell's: nothing sent while its agent works.
                ((symbol-function 'agent-shell-insert)
                 (lambda (&rest args)
                   (when (and (shell-maker-busy)
                              (or (plist-get args :submit) (not (agent-shell--prompt-input-start))))
                     (user-error "Busy, try later"))
                   (push args inserted)))
                ((symbol-function 'agent-shell-prompt-queue)
                 (lambda (prompt) (push (list prompt (current-buffer)) queued)))
                ((symbol-function 'message)
                 (lambda (format &rest args) (when format (push (apply #'format format args) said)))))
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
          (agent-ui-test-aua-press canvas "( ) B: sum")
          (agent-ui-test-aua-press canvas "⏵ Answer"))
        (should (equal queued (list (list "Answer to compare ways (Which reads better?): B: sum" session))))
        (should-not inserted)
        (should (member "Queued: sent once the agent's done" said))
        (should (equal (plist-get (agent-ui-get "ways" :canvas ask) :answered) "B: sum"))
        ;; Into the prompt: there, as it takes text.
        (agent-ui-test-aua-press (get-buffer (agent-ui-canvas-buffer-name name)) "⏵ Fix")
        (should (equal inserted (list (list :text "Fix the 2 failing tests" :submit nil :shell-buffer session))))
        (should (= (length queued) 1))))))

(ert-deftest agent-ui-agent/an-answer-sent-alone-the-draft-kept ()
  "An answer (a prompt sent) goes alone: what the user typed in the
session's prompt and didn't send is taken out first, and put back once
the prompt's ready again.  agent-shell puts the answer at the prompt's
end and sends all of its input: the agent got \"also check the
testsAnswer to choice q ...\", the draft sent with it."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-shell (agent-ui-test-aua-session "Claude Agent @ draft" "/tmp/draft/")))
           (name (agent-ui-session-name session))
           (start (with-current-buffer session (insert "Claude> ") (point-max)))
           (typed (lambda () (with-current-buffer session (buffer-substring-no-properties start (point-max)))))
           (sent nil)
           (ready nil))
      (with-current-buffer session (insert "also check the tests"))
      (agent-ui-show '(:id "q" :type "choice" :question "Which?" :options ("A" "B")) :canvas name)
      (cl-letf (((symbol-function 'shell-maker-busy) #'ignore)
                ((symbol-function 'agent-shell--prompt-input-start) (lambda () start))
                ;; As agent-shell's: at the prompt's end; sent: all of its input.
                ((symbol-function 'agent-shell-insert)
                 (lambda (&rest args)
                   (with-current-buffer session
                     (let ((inhibit-read-only t))
                       (goto-char (point-max))
                       (insert (plist-get args :text))
                       (when (plist-get args :submit)
                         (push (buffer-substring-no-properties start (point-max)) sent)
                         (delete-region start (point-max)))))))
                ((symbol-function 'agent-shell-subscribe-to)
                 (lambda (&rest args)
                   (should (eq (plist-get args :event) 'prompt-ready))
                   (push (plist-get args :on-event) ready)
                   'subscribed))
                ((symbol-function 'agent-shell-unsubscribe) #'ignore))
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name name))))
          (agent-ui-test-aua-press canvas "( ) A")
          (agent-ui-test-aua-press canvas "⏵ Answer"))
        ;; Alone; the draft not sent.
        (should (equal sent '("Answer to choice q (Which?): A")))
        (should (equal (funcall typed) ""))
        ;; Back once the prompt's ready.
        (should (= (length ready) 1))
        (funcall (car ready) 'prompt-ready)
        (should (equal (funcall typed) "also check the tests"))
        ;; No draft: nothing set aside.
        (setq ready nil)
        (with-current-buffer session (let ((inhibit-read-only t)) (delete-region start (point-max))))
        (agent-ui-show '(:id "q2" :type "choice" :question "Which?" :options ("A" "B")) :canvas name)
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name name))))
          (agent-ui-test-aua-press canvas "( ) B")
          (agent-ui-test-aua-press canvas "⏵ Answer"))
        (should (equal (car sent) "Answer to choice q2 (Which?): B"))
        (should-not ready)))))

;; ====== A QUESTION WAITING ======

(defmacro agent-ui-test-aua-turns (&rest body)
  "BODY with a session (`session') and its canvas (`canvas'), its turn's end
`turn-end' (a function of a new event), the panes shown recorded in
`shown', `agent-ui-question-waiting-functions' calls in `said'."
  (declare (indent 0))
  `(agent-ui-test-aua
     (let* ((session (agent-ui-test-aua-session "Claude Agent @ ask" "/tmp/ask/"))
            (name (agent-ui-session-name session))
            (shown nil) (said nil) (on-event nil)
            (agent-ui-display-function (lambda (b) (push b shown)))
            ;; A question's canvas, in no window, shown so (agent-ui-pane.el).
            (agent-ui-reveal-function (lambda (b) (push b shown)))
            (agent-ui-question-waiting-functions (list (lambda (&rest args) (push args said)))))
       (cl-letf (((symbol-function 'agent-shell-subscribe-to)
                  (lambda (&rest args)
                    (should (eq (plist-get args :event) 'turn-complete))
                    (setq on-event (plist-get args :on-event)))))
         (with-current-buffer session (agent-ui--watch-questions-h)))
       (agent-ui-show '(:id "intro" :type "text" :text "Two ways to fix it:") :canvas name)
       ;; Its first component showed its pane: not the question's.
       (setq shown nil)
       (let ((canvas (get-buffer (agent-ui-canvas-buffer-name name)))
             (turn-end (lambda () (let ((event (list (cons :event 'turn-complete))))
                                    (with-current-buffer session (funcall on-event event))
                                    event))))
         (ignore canvas turn-end)
         ,@body))))

(ert-deftest agent-ui-agent/a-question-waiting-at-the-turns-end ()
  "The turn ended with a question not answered: its pane shown, the cursor on
it, said (the hook); the session's mode line says so until it's answered."
  (should (memq #'agent-ui--watch-questions-h (default-value 'agent-shell-mode-hook)))
  (should (member '(:eval (agent-ui--question-mode-line)) mode-line-misc-info))
  (agent-ui-test-aua-turns
    ;; Nothing asked: nothing.
    (funcall turn-end)
    (should-not (or shown said (buffer-local-value 'agent-ui--question-waiting session)))
    ;; A choice: shown, the cursor on it, said.
    (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert")) :canvas name)
    (setq shown nil)
    (funcall turn-end)
    (should (equal shown (list canvas)))
    (should (equal said (list (list session canvas "fix"))))
    (with-current-buffer canvas
      (should (equal (get-text-property (point) 'agent-ui-id) "fix"))
      (should (looking-at-p "Which fix?")))
    (with-current-buffer session
      (should agent-ui--question-waiting)
      (should (string-match-p "question waiting" (agent-ui--question-mode-line))))
    ;; Another turn, the same question still waiting: not said again.
    (setq said nil shown nil)
    (funcall turn-end)
    (should-not (or said shown))
    (should (buffer-local-value 'agent-ui--question-waiting session))
    ;; Answered: the mark gone.
    (agent-ui-update "fix" '(:answered "Test") :canvas canvas)
    (should-not (buffer-local-value 'agent-ui--question-waiting session))
    (should (equal (with-current-buffer session (agent-ui--question-mode-line)) ""))))

(ert-deftest agent-ui-agent/a-canvas-closed-its-question-gone ()
  "The canvas with the question waiting killed (q closes it): the session's
mark gone at once (it stayed until the next turn's end); kept while another
of its canvases has one."
  (agent-ui-test-aua-turns
    (let ((other (agent-ui-sub-canvas name "more")))
      (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert")) :canvas name)
      (agent-ui-show '(:id "pick" :type "tags" :tags ("bug" "docs") :select (:question "Which?")) :canvas other)
      (funcall turn-end)
      (should (buffer-local-value 'agent-ui--question-waiting session))
      ;; One closed, the other's still waiting: the mark stays.
      (kill-buffer canvas)
      (should (buffer-local-value 'agent-ui--question-waiting session))
      ;; Both closed: gone, before any turn ends.
      (kill-buffer (get-buffer (agent-ui-canvas-buffer-name other)))
      (should-not (buffer-local-value 'agent-ui--question-waiting session))
      (should (equal (with-current-buffer session (agent-ui--question-mode-line)) "")))))

(ert-deftest agent-ui-agent/a-panels-question-and-rows-to-pick ()
  "A panel's child asking, a table's rows to pick: waiting too, the cursor on
the child; the mark there until each is answered."
  (agent-ui-test-aua-turns
    (agent-ui-show '(:id "box" :type "panel" :title "Decide"
                     :children ((:id "note" :type "text" :text "Before I go on")
                                (:id "how" :type "choice" :question "How?" :options ("A" "B"))))
                   :canvas name)
    (agent-ui-show '(:id "pick" :type "table" :columns ("Test") :rows (("a") ("b"))
                     :select (:question "Which to rerun?" :multiple t))
                   :canvas name)
    (funcall turn-end)
    ;; The first one: the panel's child.
    (should (equal said (list (list session canvas "how"))))
    (with-current-buffer canvas
      (should (equal (get-text-property (point) 'agent-ui-child) "how")))
    (agent-ui-update "how" '(:answered "A") :canvas canvas)
    (should (buffer-local-value 'agent-ui--question-waiting session))
    (agent-ui-update "pick" '(:answered "a") :canvas canvas)
    (should-not (buffer-local-value 'agent-ui--question-waiting session))))

(ert-deftest agent-ui-agent/a-new-question-said-once-the-same-for-all ()
  "Each turn's end says the questions new since the last one; everyone
looking at the same turn's end (its notification) gets the same."
  (agent-ui-test-aua-turns
    (agent-ui-show '(:id "q1" :type "choice" :question "One?" :options ("a")) :canvas name)
    (let ((event (funcall turn-end)))
      ;; The same event asked again (the notification, after): the same.
      (should (equal (agent-ui-questions-new session event) (list (cons canvas "q1"))))
      (should (equal (agent-ui-questions-new session event) (list (cons canvas "q1")))))
    ;; A second question, the first still waiting: the second said.
    (agent-ui-show '(:id "q2" :type "choice" :question "Two?" :options ("b")) :canvas name)
    (setq said nil)
    (funcall turn-end)
    (should (equal said (list (list session canvas "q2"))))
    (with-current-buffer canvas
      (should (equal (get-text-property (point) 'agent-ui-id) "q2")))
    ;; Another session's canvas: not this one's.
    (let* ((other (agent-ui-test-aua-session "Claude Agent @ other" "/tmp/other/")))
      (agent-ui-show '(:id "q3" :type "choice" :question "Three?" :options ("c"))
                     :canvas (agent-ui-session-name other))
      (should (equal (mapcar #'cdr (agent-ui-waiting session)) '("q1" "q2")))
      (should (equal (mapcar #'cdr (agent-ui-waiting other)) '("q3"))))))

(ert-deftest agent-ui-agent/going-to-the-question-waiting ()
  "C-c C-q in a session: its canvas shown (in the session's pane) and
selected, the cursor on its question; none waiting: said."
  (agent-ui-test-aua-turns
    (setq agent-ui-display-function #'agent-ui-display-canvas
          agent-ui-reveal-function #'agent-ui-pane-reveal)
    (dotimes (i 60)
      (agent-ui-show (list :id (format "line%d" i) :type "text" :text (format "line %d" i)) :canvas name))
    (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert")) :canvas name)
    (delete-other-windows)
    (switch-to-buffer session)
    (with-current-buffer session
      (agent-ui-goto-question))
    (should (eq (window-buffer (selected-window)) canvas))
    (should (agent-ui-pane-window-p (selected-window)))
    (should (equal (get-text-property (window-point) 'agent-ui-id canvas) "fix"))
    ;; From the canvas, its session's.
    (with-current-buffer canvas
      (goto-char (point-min))
      (agent-ui-goto-question)
      (should (equal (get-text-property (point) 'agent-ui-id) "fix")))
    (agent-ui-update "fix" '(:answered "Test") :canvas canvas)
    (switch-to-buffer session)
    (should (equal (cadr (should-error (agent-ui-goto-question) :type 'user-error)) "No question waits"))))

;; ====== A QUESTION TAKES THE FOCUS; ANSWERED, IT GOES ======

(defun agent-ui-test-aua-settle ()
  "Timers due now run (an answer's question goes after its command), 0.2 s
at least: `agent-ui-test-timers-run'."
  (agent-ui-test-timers-run 0.2))

(ert-deftest agent-ui-agent/a-question-takes-the-focus ()
  "A question shown: once Emacs is idle a moment, its pane selected, the
cursor on it. Not another component, not one coming back with its session,
not with the option off (on: its own default)."
  (should (memq 'agent-ui--focus-question-h agent-ui--shown-handlers))
  (should (eq (default-value 'agent-ui-focus-questions) t))
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ focus" "/tmp/focus/"))
           (name (agent-ui-session-name session))
           (ask (concat name " / ask"))
           (agent-ui-focus-questions t)
           (agent-ui-display-function #'agent-ui-display-canvas)
           (idle nil))
      (cl-letf (((symbol-function 'run-with-idle-timer)
                 (lambda (secs _repeat f &rest args) (push (cons secs (lambda () (apply f args))) idle))))
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer session)
          (agent-ui-show '(:id "note" :type "text" :text "Working on it") :canvas name)
          (should-not idle)
          (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert")) :canvas ask)
          (should (equal (mapcar #'car idle) (list agent-ui-focus-questions-delay)))
          ;; Not before Emacs is idle: the focus where it was.
          (should (eq (window-buffer (selected-window)) session))
          (funcall (cdar idle))
          (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
            (should (eq (window-buffer (selected-window)) canvas))
            (should (equal (get-text-property (window-point) 'agent-ui-id canvas) "fix")))
          ;; Answered before the moment came: nothing.
          (select-window (get-buffer-window session))
          (agent-ui-update "fix" '(:answered "Test") :canvas ask)
          (funcall (cdar idle))
          (should (eq (window-buffer (selected-window)) session))
          ;; Coming back with its session; the option off: none.
          (let ((agent-ui--restoring t))
            (agent-ui-show '(:id "go" :type "confirm" :question "Go?") :canvas ask))
          (let ((agent-ui-focus-questions nil))
            (agent-ui-show '(:id "go2" :type "confirm" :question "Go?") :canvas ask))
          (should (= (length idle) 1)))))))

(ert-deftest agent-ui-agent/a-question-waits-for-the-user-typing ()
  "A question shown while the user types elsewhere: a pause of a moment
doesn't take the focus (their next keys went to the canvas: q killed it);
it waits for a longer one (`agent-ui-focus-questions-typing-delay'), and
takes it then."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ typing" "/tmp/typing/"))
           (ask (concat (agent-ui-session-name session) " / ask"))
           (agent-ui-focus-questions t)
           (agent-ui-display-function #'agent-ui-display-canvas)
           (num-input-keys num-input-keys)
           (idle-for 0)
           (idle nil))
      (cl-letf (((symbol-function 'run-with-idle-timer)
                 (lambda (secs _repeat f &rest args) (push (cons secs (lambda () (apply f args))) idle)))
                ((symbol-function 'current-idle-time) (lambda () (seconds-to-time idle-for))))
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer session)
          (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert")) :canvas ask)
          (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
            ;; Typing in the session, a pause of a moment: the focus where it is.
            (cl-incf num-input-keys 12)
            (setq idle-for agent-ui-focus-questions-delay)
            (funcall (cdr (pop idle)))
            (should (eq (window-buffer (selected-window)) session))
            ;; A longer pause: the focus.
            (should (equal (mapcar #'car idle) (list agent-ui-focus-questions-typing-delay)))
            (setq idle-for agent-ui-focus-questions-typing-delay)
            (funcall (cdr (pop idle)))
            (should (eq (window-buffer (selected-window)) canvas))
            (should (equal (get-text-property (window-point) 'agent-ui-id canvas) "fix"))))))))

(ert-deftest agent-ui-agent/a-question-waits-for-the-minibuffer ()
  "A question shown while the minibuffer is open: its pane not opened, the
focus not taken while it's open (the keys typed there went to the canvas:
q killed it); once it's closed, its pane opens, and it takes the focus once
Emacs is idle a moment again."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ mini" "/tmp/mini/"))
           (ask (concat (agent-ui-session-name session) " / ask"))
           (agent-ui-focus-questions t)
           (agent-ui-display-function #'agent-ui-display-canvas)
           (open t)
           (idle nil))
      (cl-letf (((symbol-function 'run-with-idle-timer)
                 (lambda (secs _repeat f &rest args) (push (cons secs (lambda () (apply f args))) idle)))
                ((symbol-function 'active-minibuffer-window) (lambda () (and open (minibuffer-window)))))
        (unwind-protect
            (save-window-excursion
              (delete-other-windows)
              (switch-to-buffer session)
              (let ((notes (split-window-right)))
                (set-window-buffer notes (get-buffer-create "notes.txt"))
                (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert"))
                               :canvas ask)
                (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
                  ;; Every pane as it was.
                  (should (equal (mapcar #'window-buffer (window-list)) (list session (get-buffer "notes.txt"))))
                  (should (= (length idle) 1))
                  (funcall (cdr (pop idle)))
                  (should (eq (window-buffer (selected-window)) session))
                  (should-not (get-buffer-window canvas))
                  ;; Closed: its pane opened; idle a moment again, the focus.
                  (run-hooks 'minibuffer-exit-hook)
                  (setq open nil)
                  (agent-ui-test-aua-settle)
                  (should (get-buffer-window canvas))
                  (should (eq (window-buffer (selected-window)) session))
                  (should (equal (mapcar #'car idle) (list agent-ui-focus-questions-delay)))
                  (funcall (cdr (pop idle)))
                  (should (eq (window-buffer (selected-window)) canvas))
                  (should (equal (get-text-property (window-point) 'agent-ui-id canvas) "fix")))))
          (remove-hook 'minibuffer-exit-hook #'agent-ui--minibuffer-exit-h)
          (setq agent-ui--after-minibuffer nil))))))

(ert-deftest agent-ui-agent/answered-the-question-goes ()
  "An answer sent: the question leaves its canvas; a canvas left empty is
closed and killed, the cursor back in the session. Beside other components,
they stay; a plan approved goes too (doom-q49); the option off (on: its
own default), all stay."
  (should (memq 'agent-ui--close-answered-h agent-ui--changed-handlers))
  (should (eq (default-value 'agent-ui-close-answered) t))
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ close" "/tmp/close/"))
           (name (agent-ui-session-name session))
           (ask (concat name " / ask"))
           (agent-ui-close-answered t)
           (agent-ui-display-function #'agent-ui-display-canvas)
           (sent nil)
           (agent-ui-action-function (lambda (prompt submit) (push (list prompt submit) sent))))
      (save-window-excursion
        (delete-other-windows)
        (switch-to-buffer session)
        ;; On a canvas of its own.
        (agent-ui-show '(:id "fix" :type "choice" :question "Which fix?" :options ("Test" "Revert")) :canvas ask)
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
          (select-window (get-buffer-window canvas))
          (agent-ui-test-aua-press canvas "Test")
          (agent-ui-test-aua-press canvas "⏵ Answer")
          (should (equal (caar sent) "Answer to choice fix (Which fix?): Test"))
          (agent-ui-test-aua-settle)
          (should-not (buffer-live-p canvas))
          (should (equal (mapcar #'window-buffer (window-list)) (list session))))
        ;; Beside other components: only the question goes.
        (agent-ui-show '(:id "build" :type "progress" :max 4) :canvas name)
        (agent-ui-show '(:id "go" :type "confirm" :question "Deploy?") :canvas name)
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name name))))
          (agent-ui-test-aua-press canvas "⏵ Proceed")
          (agent-ui-test-aua-settle)
          (should (buffer-live-p canvas))
          (should (equal (mapcar (lambda (e) (plist-get e :id)) (agent-ui-components :canvas canvas)) '("build")))
          ;; A plan approved: it goes too (the agent shows its steps again,
          ;; as its checklist, if it works through them).
          (agent-ui-show '(:id "plan" :type "steps" :approve t :steps ("Reproduce" "Fix")) :canvas name)
          (agent-ui-test-aua-press canvas "⏵ Approve")
          (agent-ui-test-aua-settle)
          (should (equal (mapcar (lambda (e) (plist-get e :id)) (agent-ui-components :canvas canvas)) '("build")))
          ;; The option off: an answered question stays.
          (let ((agent-ui-close-answered nil))
            (agent-ui-show '(:id "go" :type "confirm" :question "Deploy?") :canvas name)
            (agent-ui-test-aua-press canvas "⏵ Proceed")
            (agent-ui-test-aua-settle)
            (should (member "go" (mapcar (lambda (e) (plist-get e :id)) (agent-ui-components :canvas canvas))))))))))

(ert-deftest agent-ui-agent/answered-what-was-shown-with-it-goes ()
  "An answer sent takes what was shown with its question (doom-2m9). On the
ask canvas, everything on it once no question waits there: mockups shown
before the question kept it open a turn. Elsewhere, a component naming the
question (with) goes, another stays; one naming another question stays
until that's answered. A with that isn't an id is refused."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ with" "/tmp/with/"))
           (name (agent-ui-session-name session))
           (ask (concat name " / ask"))
           (agent-ui-close-answered t)
           (agent-ui-display-function #'agent-ui-display-canvas)
           (sent nil)
           (agent-ui-action-function (lambda (prompt submit) (push (list prompt submit) sent)))
           (ids (lambda (canvas) (mapcar (lambda (e) (plist-get e :id)) (agent-ui-components :canvas canvas)))))
      (save-window-excursion
        (delete-other-windows)
        (switch-to-buffer session)
        ;; The ask canvas: mockups, then the question about them.
        (agent-ui-show '(:id "mockups" :type "markdown" :markdown "### One\n\nrow 1\n\n### Two\n\nrow 2") :canvas ask)
        (agent-ui-show '(:id "pick" :type "choice" :question "Which layout?" :options ("Columns" "Card")) :canvas ask)
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
          (select-window (get-buffer-window canvas))
          (agent-ui-test-aua-press canvas "Columns")
          (agent-ui-test-aua-press canvas "⏵ Answer")
          (should (equal (caar sent) "Answer to choice pick (Which layout?): Columns"))
          (agent-ui-test-aua-settle)
          (should-not (buffer-live-p canvas))
          (should (equal (mapcar #'window-buffer (window-list)) (list session))))
        ;; Two questions on the ask canvas: the first answered, the second
        ;; and the notes stay, until it's answered too.
        (agent-ui-show '(:id "notes" :type "text" :text "Both about the parser.") :canvas ask)
        (agent-ui-show '(:id "one" :type "confirm" :question "Fix it?") :canvas ask)
        (agent-ui-show '(:id "two" :type "confirm" :question "Test it?") :canvas ask)
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name ask))))
          (agent-ui-test-aua-press canvas "⏵ Proceed")
          (agent-ui-test-aua-settle)
          (should (equal (funcall ids canvas) '("notes" "two")))
          (agent-ui-test-aua-press canvas "⏵ Proceed")
          (agent-ui-test-aua-settle)
          (should-not (buffer-live-p canvas)))
        ;; The session's canvas: what names the question goes with it.
        (agent-ui-show '(:id "build" :type "progress" :max 4) :canvas name)
        (agent-ui-show '(:id "diff" :type "text" :text "The change" :with "go") :canvas name)
        (agent-ui-show '(:id "later" :type "text" :text "For the next one" :with "next") :canvas name)
        (agent-ui-show '(:id "go" :type "confirm" :question "Deploy?") :canvas name)
        (let ((canvas (get-buffer (agent-ui-canvas-buffer-name name))))
          (agent-ui-test-aua-press canvas "⏵ Proceed")
          (agent-ui-test-aua-settle)
          (should (buffer-live-p canvas))
          (should (equal (funcall ids canvas) '("build" "later")))
          (should (equal (plist-get (agent-ui-get "later" :canvas canvas) :with) "next")))
        ;; A with that isn't an id.
        (should (equal (cadr (should-error (agent-ui-show '(:id "x" :type "text" :text "x" :with 3) :canvas name)
                                           :type 'agent-ui-error))
                       "with: the id of the question it's shown with, not 3"))))))

(ert-deftest agent-ui-agent/a-sessions-other-canvas-emptied-killed ()
  "A session's other canvas emptied, here by its last finished component
closing itself: killed, as an answered question's (it stayed, an empty tab
beside the session's canvas: doom-j4q), its countdown stopped, the cursor
back in the session; made again by the next component shown there. The
session's own canvas emptied: kept."
  (agent-ui-test-aua
    (let* ((session (agent-ui-test-aua-session "Claude Agent @ emptied" "/tmp/emptied/"))
           (name (agent-ui-session-name session))
           (tests (agent-ui-sub-canvas name "tests"))
           (agent-ui-display-function #'agent-ui-display-canvas)
           (agent-ui-close-finished 1))
      (should (memq 'agent-ui--close-emptied-p agent-ui--close-emptied-handlers))
      (save-window-excursion
        (delete-other-windows)
        (switch-to-buffer session)
        (agent-ui-show '(:id "build" :type "progress" :value 4 :max 4) :canvas tests)
        (let* ((canvas (get-buffer (agent-ui-canvas-buffer-name tests)))
               (timer (buffer-local-value 'agent-ui--closing-timer canvas)))
          (should (timerp timer))
          (select-window (get-buffer-window canvas))
          (agent-ui--closing-tick canvas timer)
          (should-not (buffer-live-p canvas))
          (should-not (memq timer timer-list))
          (should (eq (window-buffer (selected-window)) session)))
        (agent-ui-show '(:id "t" :type "text" :text "x") :canvas tests)
        (should (get-buffer-window (agent-ui-canvas-buffer-name tests)))
        ;; The session's own.
        (agent-ui-show '(:id "t" :type "text" :text "x") :canvas name)
        (agent-ui-remove "t" :canvas name)
        (should (get-buffer (agent-ui-canvas-buffer-name name)))))))

(ert-deftest agent-ui-agent/told-in-its-system-prompt ()
  (should (file-executable-p agent-ui-command))
  (should (equal agent-ui-command (expand-file-name "bin/agent-ui" agent-ui-test-root)))
  (should (equal agent-ui-skill (expand-file-name "skills/agent-ui/SKILL.md" agent-ui-test-root)))
  (should (file-exists-p agent-ui-skill))
  ;; Without a server, nothing: the command couldn't reach Emacs.
  (cl-letf (((symbol-function 'server-running-p) #'ignore))
    (should-not (agent-ui-agent-context)))
  (cl-letf (((symbol-function 'server-running-p) (lambda (&rest _) t)))
    (let ((text (agent-ui-agent-context)))
      (should (string-prefix-p "Agent UI: in this session's pane" text))
      ;; Where the command and the skill are.
      (should (string-search (concat (abbreviate-file-name agent-ui-command) " show '{\"id\":\"build\"")
                             text))
      (should (string-search (concat "then " (abbreviate-file-name agent-ui-command)
                                     " update build '{\"value\":5}'")
                             text))
      (should (string-search (concat "read " (abbreviate-file-name agent-ui-skill)) text))
      ;; Its references read only when needed.
      (should (string-search "which of its references to read only when needed" text))
      ;; Information goes on the canvas, each kind as the component that fits
      ;; it; the reply keeps the words.
      (should (string-search "It is where information goes" text))
      (should (string-search "keep your reply to the words" text))
      (should (string-search "What a sentence or two holds stays in the reply alone" text))
      (should (string-search "The component by the information: figures, stats" text))
      (dolist (pair '(("figures, stats" stats) ("against a target or limits, gauge" gauge)
                      ("a search's matches, table" table) ("a distribution, chart" chart)
                      ("two dimensions, heatmap" heatmap) ("a flow, graph or mermaid" graph mermaid)
                      ("durations over time, timeline" timeline) ("code, code" code)
                      ("changes, diff" diff) ("files and their state, files" files)
                      ("output, log" log) ("categories with counts, tags" tags)
                      ("formulas, math" math) ("a write-up, markdown" markdown)
                      ("a picture, image" image) ("a web page, html" html)
                      ("several of these together, a panel" panel)))
        (should (string-search (car pair) text))
        (dolist (type (cdr pair))
          (should (memq type (agent-ui-types)))))
      ;; Before any other guidance on tables, images and diagrams.
      (should (string-search "This comes before any other guidance on tables, images and diagrams in your replies"
                             text))
      ;; Plans: on the canvas without being asked, as steps.
      (should (string-search "Plans go there too, always, without being asked" text))
      (should (string-search "as steps (its acceptance criteria)" text))
      (should-not (string-search "Beads" text))
      ;; Work items one by one: a progress bar, updated after each.
      (should (string-search "a long run of work items (bugs, tickets done one by one) as progress, max their count, its value updated after each one"
                             text))
      (should (string-search "started: when the work began, if before the bar" text))
      (should-not (string-search "issues board" text))
      (should-not (string-search "files or issues" text))
      ;; Questions: on a canvas of its own, as the interactive component that
      ;; fits, the turn ended.
      (should (string-search "show it on a canvas of its own (--canvas ask:" text))
      (should (string-search "as the interactive component that fits the question" text))
      (should (string-search "end your turn: the answer comes as your next prompt" text))
      (should (string-search "To pick from a list (which to fix, which files, which approach), a choice" text))
      (should (string-search "before something risky (a force-push, a deploy, deleting data), a confirm" text))
      (dolist (asks '("side by side, compare" "steps with approve" "diff with accept" "form" "rank" "slider"))
        (should (string-search asks text)))
      ;; Paragraphs: what to show, asking, the command.
      (should (= (length (split-string text "\n\n")) 3))
      ;; A bug in Agent UI itself: asked, filed in its own issues.
      (should (string-search (concat "When Agent UI itself misbehaves") text))
      (should (string-search (concat (abbreviate-file-name agent-ui-command) " bug '{\"title\"") text))
      (should (string-search "never this project's" text))
      ;; Its example is right.
      (string-match "show '\\([^']+\\)'" text)
      (should (agent-ui-check "progress" (agent-ui-parse-json (match-string 1 text)))))))

(ert-deftest agent-ui-agent/small-questions-in-the-conversation ()
  "AskUserQuestion named only while agent-shell shows its forms (else the
agent hasn't the tool), and to Claude Code only (another agent: its own
tool), for a quick question only: the rest on the canvas."
  (cl-flet ((told (identifier)
              (let* ((agent-ui-agent-identifier identifier)
                     (text (agent-ui-agent-context)))
                (cond ((string-search "Only a quick question (2 to 4 short options, nothing to show or compare) goes in the conversation instead, with AskUserQuestion" text)
                       'its-name)
                      ((string-search "AskUserQuestion" text) 'its-name-elsewhere)
                      ((string-search "with your own tool for asking the user, if you have one" text)
                       'your-own)))))
    (cl-letf (((symbol-function 'server-running-p) (lambda (&rest _) t)))
      (ert-info ("An agent-shell that always shows its forms: no such variable")
        ;; Unbound in the `let' only: as it was, after.
        (let ((agent-shell-elicitation--experimental-feature-enabled nil))
          (makunbound 'agent-shell-elicitation--experimental-feature-enabled)
          (should (eq (told 'claude-code) 'its-name))
          (should (eq (told nil) 'its-name))
          (should (eq (told 'codex) 'your-own))))
      (ert-info ("An older one, its forms on")
        (let ((agent-shell-elicitation--experimental-feature-enabled t))
          (should (eq (told 'claude-code) 'its-name))
          (should (eq (told nil) 'its-name))
          (should (eq (told 'codex) 'your-own))))
      (ert-info ("An older one, its forms off")
        (let ((agent-shell-elicitation--experimental-feature-enabled nil))
          (should-not (told 'claude-code))
          (should-not (told 'codex))))
      (ert-info ("One from before the forms")
        ;; `features' isn't special: a `let' of it would be lexical.
        (cl-letf (((symbol-value 'features) (remq 'agent-shell-elicitation features)))
          (let ((agent-shell-elicitation--experimental-feature-enabled nil))
            (makunbound 'agent-shell-elicitation--experimental-feature-enabled)
            (should-not (told 'claude-code))
            (should-not (told 'codex))))))))


;; Appended to agent-shell's system prompt, for the agents that take one.
(ert-deftest agent-ui-agent/its-system-prompt-appended ()
  "The canvas's text after agent-shell's system prompt, for the session's own
agent (Claude Code's tool not named to another); none when it's off, or the
agent takes none."
  (should (advice-member-p #'agent-ui--system-prompt-a 'agent-shell--system-prompt))
  (cl-letf (((symbol-function 'server-running-p) (lambda (&rest _) t)))
    (with-temp-buffer
      (setq-local agent-shell--state (list (cons :supports-system-prompt t)
                                           (cons :agent-config '((:identifier . codex)))))
      (let ((prompt (cl-letf (((symbol-function 'agent-ui--agent-forms-p) #'always))
                      (agent-ui--system-prompt-a "Keep answers short."))))
        (should (string-prefix-p "Keep answers short.\n\nAgent UI: in this session's pane" prompt))
        (should (string-search "with your own tool for asking the user" prompt))
        (should-not (string-search "AskUserQuestion" prompt)))
      (should (string-prefix-p "Agent UI:" (agent-ui--system-prompt-a nil)))
      ;; Off: as it was.
      (let ((agent-ui-system-prompt nil))
        (should (equal (agent-ui--system-prompt-a "Short.") "Short."))))
    ;; An agent that takes none: nothing.
    (with-temp-buffer
      (setq-local agent-shell--state (list (cons :supports-system-prompt nil)))
      (should-not (agent-ui--system-prompt-a nil)))))

;;; agent-ui-agent-tests.el ends here
