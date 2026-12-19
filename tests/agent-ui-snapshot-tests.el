;;; agent-ui-snapshot-tests.el --- Tests for Agent UI: snapshot  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-snapshot.el: components in the conversation. A snapshot: the
;; component as an SVG (its text in its colours, a chart's own SVG nested) in
;; the agent's .agent-shell/images/, with a Markdown link for its reply; an
;; component into its session's prompt, as text.

;;; Code:

(require 'agent-ui-test-helper)

;; ====== HELPERS ======

(defmacro agent-ui-test-aush (&rest body)
  "BODY with a canvas of its own (`canvas', killed after), no window shown,
`dir' a temp folder."
  (declare (indent 0))
  `(let* ((agent-ui-default-canvas (make-temp-name "snapshot-"))
          (agent-ui-display-function #'ignore)
          (dir (file-name-as-directory (make-temp-file (agent-ui-test-tmp-file "snap-") t)))
          (canvas (progn (agent-ui-show '(:id "first" :type "text" :text "x")) (agent-ui-canvas))))
     ;; Not every test writes into its folder.
     (ignore dir)
     (unwind-protect (progn ,@body)
       (kill-buffer canvas))))

(defun agent-ui-test-aush-read (file)
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

;; ====== AS SVG ======

(ert-deftest agent-ui-snapshot/text-as-svg ()
  (let* ((text (concat (propertize "Done" 'face 'agent-ui-success) " & "
                       (propertize "<b>" 'face 'bold) "\n" "second line"))
         (svg (agent-ui-snapshot-svg text (agent-ui-context :width 40 :char-width 8 :line-height 16))))
    (should (string-prefix-p "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"" svg))
    ;; Each run at its column, escaped, bold where its face is.
    (should (string-match-p "<text x=\"8\" y=\"20\" fill=\"#[0-9a-fA-F]+\"[^>]*>Done</text>" svg))
    (should (string-match-p "<text x=\"48\" [^>]*>&amp;</text>" svg))
    (should (string-match-p "<text x=\"64\" [^>]*font-weight=\"bold\">&lt;b&gt;</text>" svg))
    (should (string-match-p "<text x=\"8\" y=\"36\" [^>]*>second</text><text x=\"64\" y=\"36\" [^>]*>line</text>" svg))
    ;; Wide as its longest line, two lines high, padded.
    (should (string-match-p "width=\"104\" height=\"48\"" svg))
    ;; On the theme's background; :transparent, on none of its own.
    (should (string-match-p "<rect width=\"100%\" height=\"100%\" rx=\"6\" fill=" svg))
    (should-not (string-match-p "<rect "
                                (agent-ui-snapshot-svg text (plist-put (agent-ui-context :width 40 :char-width 8 :line-height 16)
                                                                       :transparent t))))
    ;; It reads as an image.
    (should (create-image svg 'svg t))))

;; doom-ht6.172
(ert-deftest agent-ui-snapshot/an-svgs-size ()
  "An SVG's size: its first tag's width and height attributes, whatever
comes after them (an svg-print's version and xmlns), not another
attribute ending in width (stroke-width, taken for its width when it
came after it)."
  (should (equal (agent-ui-snapshot--svg-size "<svg width=\"16\" height=\"17\" version=\"1.1\" xmlns=\"http://www.w3.org/2000/svg\"><text>x</text></svg>")
                 '(16 . 17)))
  (should (equal (agent-ui-snapshot--svg-size "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"102.87\" height=\"16\"/>")
                 '(102.87 . 16)))
  (should (equal (agent-ui-snapshot--svg-size "<svg width=\"16\" stroke-width=\"2\" height=\"17\"><rect width=\"3\" height=\"4\"/></svg>")
                 '(16 . 17)))
  (should-not (agent-ui-snapshot--svg-size "<svg viewBox=\"0 0 10 10\"><rect width=\"3\" height=\"4\"/></svg>")))

(ert-deftest agent-ui-snapshot/text-at-the-svgs-weight ()
  "A snapshot's text (and a panel row's, drawn so) at
`agent-ui-svg-font-weight', on its root; bold runs stay bold."
  (let* ((agent-ui-svg-font-weight 600)
         (svg (agent-ui-snapshot-svg (concat "plain " (propertize "strong" 'face 'bold))
                                     (agent-ui-context :width 40 :char-width 8 :line-height 16))))
    (should (string-match-p "\\`<svg [^>]* font-weight=\"600\"" svg))
    (should (string-match-p "font-weight=\"bold\">strong</text>" svg))
    (should (create-image svg 'svg t))))

(ert-deftest agent-ui-snapshot/a-chart-nested ()
  (let* ((ctx (agent-ui-context :width 40 :graphic t :char-width 8 :line-height 16))
         (text (agent-ui-render '(:type "chart" :title "T" :values (1 3 2)) ctx))
         (svg (agent-ui-snapshot-svg text ctx)))
    (should (string-match-p ">T</text>" svg))
    ;; The chart's own SVG, under its title.
    (should (string-match-p "<svg x=\"8\" y=\"24\" width=\"320\"" svg))
    (should (string-match-p "<polyline" svg))))

;; A bar's blocks: rectangles (full ones joined), ░ faint, the rest text.
(ert-deftest agent-ui-snapshot/an-image-where-it-is-in-its-line ()
  ;; A chart's SVG after a border's text (a panel's line): nested at its
  ;; column, the text after it past its width; the line as high as it.
  (let* ((chart "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"32\"><rect/></svg>")
         (line (concat "│ " (propertize "chart" 'display (list 'image :type 'svg :data chart)) " │"))
         (svg (agent-ui-snapshot-svg (concat line "\nnext") (agent-ui-context :width 40 :char-width 8 :line-height 16))))
    (should (string-match-p "<svg x=\"24\" y=\"8\" xmlns" svg))
    (should-not (string-match-p ">chart</text>" svg))
    ;; The border after it in its column (column 8: its line at x 76), down
    ;; to the line's bottom (the image's): no gap to the next line.
    (should (string-match-p "M76.0 16.0L76.0 8.0M76.0 16.0L76.0 40.0" svg))
    (should (string-match-p "<text x=\"8\" y=\"52\" [^>]*>next</text>" svg))
    ;; A filler after an image (a panel's): in the image's last column, the
    ;; border right after (45 px: 6 columns, its line at x 60).
    (let ((svg (agent-ui-snapshot-svg
                (concat (propertize "i" 'display (list 'image :type 'svg :data "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"45\" height=\"16\"/>"))
                        (propertize " " 'display '(space :width (3))) "│")
                (agent-ui-context :width 40 :char-width 8 :line-height 16))))
      (should (string-match-p "<path d=\"M60.0 16.0L60.0 8.0" svg)))
    ;; Words held to their cells' width.
    (should (string-match-p "textLength=\"32\" lengthAdjust=\"spacingAndGlyphs\">next</text>" svg))))

(ert-deftest agent-ui-snapshot/box-drawing-as-lines ()
  ;; A table's borders: lines from each cell's centre to its sides, meeting
  ;; from line to line; none as text.
  (let ((svg (agent-ui-snapshot-svg "a│b\n─┼─\n╭╯" (agent-ui-context :width 40 :char-width 8 :line-height 16))))
    (should-not (string-match-p ">[│─┼╭╯]+</text>" svg))
    ;; │ in column 1 of line 1: x 20, from y 16 to 8 (the top) and 24.
    (should (string-match-p "<path d=\"M20.0 16.0L20.0 8.0M20.0 16.0L20.0 24.0\" stroke=\"#[0-9a-fA-F]+\" stroke-width=\"1\" fill=\"none\"/>" svg))
    ;; ┼ under it: all four sides, its vertical on the same x.
    (should (string-match-p "M20.0 32.0L20.0 24.0M20.0 32.0L20.0 40.0M20.0 32.0L16.0 32.0M20.0 32.0L24.0 32.0" svg))
    ;; ─ beside it: across its cell.
    (should (string-match-p "M28.0 32.0L24.0 32.0M28.0 32.0L32.0 32.0" svg))
    ;; ╭: a curve from its bottom to its right.
    (should (string-match-p "M12.0 56.0Q12.0 48.0 16.0 48.0" svg))))

(ert-deftest agent-ui-snapshot/bars-as-rectangles ()
  (let ((svg (agent-ui-snapshot-svg "███▌░░  50%" (agent-ui-context :width 20 :char-width 8 :line-height 16))))
    (should (string-match-p "<rect x=\"8\" y=\"[0-9]+\" width=\"24\" height=\"11\"" svg))
    (should (string-match-p "<rect x=\"32\" [^>]*width=\"4.0\"" svg))
    (should (= 2 (cl-count ?\n (replace-regexp-in-string "fill-opacity=\"0.25\"" "\n" svg))))
    (should (string-match-p "<text x=\"72\" [^>]*>50%</text>" svg))
    (should-not (string-match-p "█" svg))))

;; An image component's: its file embedded, at its shown size.
(ert-deftest agent-ui-snapshot/an-image-embedded ()
  (let* ((file (expand-file-name "images/splash.svg" data-directory))
         (ctx (agent-ui-context :width 40 :graphic t :char-width 8 :line-height 16))
         (text (agent-ui-render (list :type "image" :file file :title "Splash") ctx)))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'imagep) #'always)
              ((symbol-function 'image-size) (lambda (&rest _) '(120 . 90))))
      (let ((svg (agent-ui-snapshot-svg text ctx)))
        (should (string-match-p ">Splash</text>" svg))
        (should (string-match-p "<g transform=\"translate(8 24)\"><image width=\"120\" height=\"90\" href=\"data:image/svg\\+xml;base64," svg))
        ;; Under its title: padding, its title, the image, padding (8 16 90 8).
        (should (string-match-p "height=\"122\"" svg))))
    ;; Where its size can't be had (a terminal): its line, not an error.
    (should (agent-ui-snapshot-svg text ctx))))

;; A run on a colour of its own (a GUI bar's): a rectangle of it.
(ert-deftest agent-ui-snapshot/backgrounds-as-rectangles ()
  (let ((svg (agent-ui-snapshot-svg (concat (propertize "   " 'face '(:background "#51afef")) " 50%")
                                    (agent-ui-context :width 20 :char-width 8 :line-height 16))))
    (should (string-match-p "<rect x=\"8\" y=\"[0-9]+\" width=\"24\" height=\"11\" fill=\"#51afef\"/>" svg))
    (should (string-match-p ">50%</text>" svg))))

(ert-deftest agent-ui-snapshot/colours-as-svg-reads-them ()
  "A colour a terminal's theme names (brightblack isn't CSS's: drawn black)
as the #RRGGBB Emacs shows; #RRGGBB as it is; one Emacs doesn't know as it
is."
  (should (equal (agent-ui-snapshot--css "#51afef") "#51afef"))
  (should (equal (agent-ui-snapshot--css "red") "#ff0000"))
  (should (equal (agent-ui-snapshot--css "no-such-colour") "no-such-colour"))
  (should-not (agent-ui-snapshot--css nil))
  (let ((svg (agent-ui-snapshot-svg (concat (propertize "ok" 'face '(:foreground "red"))
                                            (propertize "  " 'face '(:background "blue")))
                                    (agent-ui-context :width 20 :char-width 8 :line-height 16))))
    (should (string-match-p "fill=\"#ff0000\"" svg))
    (should (string-match-p "fill=\"#0000ff\"" svg))
    (should-not (string-match-p "fill=\"\\(red\\|blue\\)\"" svg))))

(ert-deftest agent-ui-snapshot/a-terminal-s-cells-a-picture-s ()
  "Drawn for a terminal (cells of a column and a line, 1 pixel each to an
SVG): a picture's cells; the GUI's as they are."
  (let ((tty (agent-ui-snapshot--sized (agent-ui-context :width 40 :char-width 1 :line-height 1))))
    (should (equal (list (plist-get tty :char-width) (plist-get tty :line-height)) '(8 17))))
  (let ((gui (agent-ui-snapshot--sized (agent-ui-context :width 40 :graphic t :char-width 11 :line-height 25))))
    (should (equal (list (plist-get gui :char-width) (plist-get gui :line-height)) '(11 25)))))

;; ====== A SNAPSHOT ======

(ert-deftest agent-ui-snapshot/saved-for-the-reply ()
  (agent-ui-test-aush
    (agent-ui-show '(:id "build" :type "progress" :title "Build [main]" :value 3 :max 4))
    (let* ((snap (agent-ui-snapshot "build" :directory dir))
           (file (plist-get snap :file)))
      (should (string-prefix-p (expand-file-name ".agent-shell/images/agent-ui-build-" dir) file))
      (should (string-suffix-p ".svg" file))
      (should (string-match-p ">3/4</text><text x=\"[0-9]+\" y=\"[0-9]+\" [^>]*>75%</text>" (agent-ui-test-aush-read file)))
      (should (equal (plist-get snap :markdown) (format "![Build [main)](%s)" file)))
      ;; Again within the second: another file, the first kept.
      (let ((again (plist-get (agent-ui-snapshot "build" :directory dir) :file)))
        (should-not (equal again file))
        (should (file-exists-p file))))
    ;; Through the command line's way in: in the agent's directory.
    (let* ((agent-ui--request-cwd dir)
           (reply (agent-ui-do "snapshot" "build" nil canvas)))
      (should (eq (plist-get reply :ok) t))
      (should (file-exists-p (plist-get reply :file))))
    (should (string-match-p "no component \"nope\""
                            (agent-ui-error-message
                             (should-error (agent-ui-snapshot "nope" :directory dir) :type 'agent-ui-error))))))

(ert-deftest agent-ui-snapshot/as-wide-as-its-session ()
  "Taken from a 40-column session: drawn to fit it, padding included, not
at 80 columns (agent-shell scales it to its window: its text at half
size); without a session's window, at 80."
  (agent-ui-test-aush
    (let ((session (generate-new-buffer "Claude Agent @ snap"))
          (text (mapconcat (lambda (i) (format "word%d" i)) (number-sequence 1 40) " ")))
      (unwind-protect
          (save-window-excursion
            (agent-ui-show (list :id "long" :type "text" :text text))
            (cl-flet ((svg-columns ()
                        (let ((svg (agent-ui-test-aush-read (plist-get (agent-ui-snapshot "long" :directory dir) :file))))
                          (string-match "<svg[^>]* width=\"\\([0-9]+\\)\"" svg)
                          ;; A terminal's cells: 8 pixels wide.
                          (/ (string-to-number (match-string 1 svg)) 8))))
              (should (> (svg-columns) 70))
              (with-current-buffer canvas (setq agent-ui--session-buffer session))
              (delete-other-windows)
              (switch-to-buffer session)
              (split-window-right 40)
              (should (<= (window-max-chars-per-line (get-buffer-window session)) 40))
              (should (<= (svg-columns) (window-max-chars-per-line (get-buffer-window session))))
              (should (> (svg-columns) 30))
              ;; Its window gone: at 80 again.
              (delete-window (get-buffer-window session))
              (switch-to-buffer "*scratch*")
              (should (> (svg-columns) 70))))
        (kill-buffer session)))))

(ert-deftest agent-ui-snapshot/no-buttons-in-it ()
  "A snapshot is still: a component's actions, a table's row buttons, a
choice's note and Answer left out (they'd do nothing in an image); the
canvas keeps them."
  (agent-ui-test-aush
    (agent-ui-show '(:id "t" :type "text" :text "2 failed"
                     :actions ((:label "Fix them" :prompt "Fix the 2 failing tests"))))
    (agent-ui-show '(:id "tab" :type "table" :columns ("Test" "Result") :rows (("lexer" "failed"))
                     :row-actions ((:label "Show" :prompt "Show me {Test}"))))
    (agent-ui-show '(:id "c" :type "choice" :question "Which fix?" :options ("Change the test" "Revert it")
                     :note t))
    (dolist (id '("t" "tab" "c"))
      (let ((svg (agent-ui-test-aush-read (plist-get (agent-ui-snapshot id :directory dir) :file))))
        (should-not (string-match-p "⏵" svg))
        (should-not (string-match-p "Add a note" svg))))
    (let ((svg (agent-ui-test-aush-read (plist-get (agent-ui-snapshot "tab" :directory dir) :file))))
      (should (string-match-p "lexer" svg)))
    (let ((svg (agent-ui-test-aush-read (plist-get (agent-ui-snapshot "c" :directory dir) :file))))
      ;; A word a <text> each.
      (should (string-match-p ">fix\\?<" svg))
      (should (string-match-p ">Revert<" svg)))
    ;; On the canvas: there.
    (with-current-buffer canvas
      (agent-ui--flush)
      (dolist (button '("⏵ Fix them" "⏵ Show" "⏵ Answer" "Add a note"))
        (should (save-excursion (goto-char (point-min)) (search-forward button nil t)))))
    ;; Drawn for a still picture: none; else, as on the canvas.
    (let ((component '(:type "text" :text "x" :actions ((:label "Go" :prompt "go")))))
      (should-not (string-match-p "⏵" (agent-ui-render component (agent-ui-context :still t))))
      (should (string-match-p "⏵ Go" (agent-ui-render component (agent-ui-context)))))))

;; ====== INTO THE PROMPT ======


;; ====== LINKS ======

(ert-deftest agent-ui-snapshot/a-link-to-an-component ()
  (agent-ui-test-aush
    (should (equal (agent-ui-link "Claude Agent @ doom" "lat")
                   "agent-ui://canvas/Claude%20Agent%20%40%20doom#lat"))
    (should (equal (agent-ui-link "a") "agent-ui://canvas/a"))
    ;; browse-url opens it.
    (should (equal (browse-url-select-handler "agent-ui://canvas/x#y") #'agent-ui-open-link))
    (agent-ui-show '(:id "b" :type "text" :text "second"))
    (let ((link (agent-ui-link agent-ui-default-canvas "b")))
      (save-window-excursion
        (delete-other-windows)
        (let ((agent-ui-display-function #'agent-ui-display-canvas)
              (other (selected-window)))
          (ignore other)
          (should (eq (agent-ui-open-link link) canvas))
          ;; Its pane shown, selected, the cursor on the component.
          (should (eq (window-buffer (selected-window)) canvas))
          (should (equal (get-text-property (point) 'agent-ui-id) "b"))
          (should (looking-at "second")))))
    ;; Its show's reply has it.
    (should (equal (plist-get (agent-ui-do "show" nil '(:id "c" :type "text" :text "x") canvas) :link)
                   (agent-ui-link agent-ui-default-canvas "c")))
    (should-error (agent-ui-open-link "agent-ui://canvas/no-such-canvas#x") :type 'user-error)))

(ert-deftest agent-ui-snapshot/links-handled-browse-url-not-loaded ()
  "The mode on doesn't load browse-url (url, auth-source, eieio with it:
0.2 s of Emacs's start); its links' handler comes once it's loaded, not
if the mode was turned off meanwhile. It loaded it before (the first
value t)."
  (should (equal (agent-ui-test-fresh
                  '(list (featurep 'browse-url)
                         (progn (require 'browse-url)
                                (equal (browse-url-select-handler "agent-ui://canvas/x#y") #'agent-ui-open-link))))
                 '(nil t)))
  (should-not (agent-ui-test-fresh
               '(progn (agent-ui-mode -1)
                       (require 'browse-url)
                       (member agent-ui--link-handler browse-url-handlers)))))

(ert-deftest agent-ui-snapshot/agent-shell-draws-it-as-a-link ()
  ;; As the agent's reply has it: a link agent-shell opens with browse-url.
  (require 'agent-shell-markdown)
  (with-temp-buffer
    (insert "See [the graph](agent-ui://canvas/Claude%20Agent%20%40%20doom#lat).")
    (agent-shell-markdown-replace-markup :render-images nil :highlight-blocks t :complete t)
    (should (equal (buffer-string) "See the graph."))
    (goto-char (point-min))
    (search-forward "graph")
    (should (equal (agent-shell-markdown-link-url-at-point (1- (point)))
                   "agent-ui://canvas/Claude%20Agent%20%40%20doom#lat"))))

;; ====== TEXT IN A TERMINAL'S COLOURS ======

(ert-deftest agent-ui-snapshot/ansi-colours ()
  ;; #RRGGBB as it is (not as the selected frame would show it).
  (should (equal (agent-ui--ansi-rgb "#51afef") "81;175;239"))
  (cl-letf (((symbol-function 'agent-ui-snapshot--bold-p) (lambda (face) (eq face 'bold)))
            ((symbol-function 'agent-ui-snapshot--color)
             (lambda (face attribute fallback)
               (pcase (list face attribute)
                 ('(default :foreground) "#bbc2cf") ('(default :background) "#282c34")
                 (`(agent-ui-accent :foreground) "#51afef")
                 (`((:background "#98be65") :background) "#98be65")
                 (_ fallback)))))
    (let ((text (concat (propertize "T" 'face 'bold) "\n"
                        (propertize "██" 'face 'agent-ui-accent) " 12\n"
                        (propertize "  " 'face '(:background "#98be65")))))
      (should (equal (agent-ui-ansi text)
                     (concat "\e[1mT\e[0m\n"
                             "\e[38;2;81;175;239m██\e[0m 12\n"
                             "\e[48;2;152;190;101m  \e[0m")))))
  ;; Plain text: as it is.
  (should (equal (agent-ui-ansi "plain\nlines") "plain\nlines")))

(ert-deftest agent-ui-snapshot/ansi-a-button-s-icon-in-its-face-s-colour ()
  "A button in a face of its own (a risky confirm's, `agent-ui-error'): its
icon in that face's colour too, not underlined.  A plist inheriting the
face would have lost it: a plist's own colours are read, not what it
inherits."
  (let ((face-attribute (symbol-function 'face-attribute)))
    (cl-letf (((symbol-function 'face-attribute)
               (lambda (face attribute &rest args)
                 (cond ((and (eq face 'agent-ui-error) (eq attribute :foreground)) "#ff6c6b")
                       ((and (eq face 'agent-ui-error) (eq attribute :weight)) 'normal)
                       ((and (eq face 'default) (memq attribute '(:foreground :background))) "unspecified")
                       (t (apply face-attribute face attribute args))))))
      (should (equal (agent-ui-ansi (agent-ui-button-label "Delete" 'agent-ui-error))
                     "\e[38;2;255;108;107m⏵ \e[0m\e[38;2;255;108;107mDelete\e[0m")))))

(ert-deftest agent-ui-snapshot/render-ansi ()
  (agent-ui-test-aush
    (let ((component '(:type "chart" :kind "bar" :labels ("a") :values (3) :title "T")))
      (let ((agent-ui--request-options '("ansi")))
        (should (string-match-p "\\`\e\\[1mT\e\\[0m\na  \e\\["
                                (plist-get (agent-ui-do "render" nil component canvas) :text))))
      ;; Without --ansi: plain, as before.
      (should-not (string-match-p "\e" (plist-get (agent-ui-do "render" nil component canvas) :text))))))

;; ====== AS A PDF ======

(ert-deftest agent-ui-snapshot/a-session-s-canvas-as-a-pdf ()
  "SPC m e in a session's canvas (no notice there: only project dashboards have
one): what it shows now, its components still, a PDF in its directory's
.agent-shell/pdf/, named after it; said where."
  (let* ((dir (file-name-as-directory (make-temp-file "canvas-pdf-" t)))
         (canvas (let ((default-directory dir)) (agent-ui-canvas "Claude")))
         (calls nil) (svg-text nil))
    (unwind-protect
        (cl-letf (((symbol-function 'call-process)
                   (lambda (program _in _out _display &rest args)
                     (push (cons program args) calls)
                     (setq svg-text (with-temp-buffer (insert-file-contents (car (last args))) (buffer-string)))
                     (with-temp-file (nth 3 args) (insert "%PDF-1.5"))
                     0))
                  ((symbol-function 'executable-find) (lambda (name &rest _) (concat "/bin/" name))))
          (agent-ui-show '(:type "text" :id "a" :text "first") :canvas canvas)
          (agent-ui-show '(:type "table" :id "t" :columns ("Test" "Result") :rows (("lexer" "passed"))
                                 :row-actions ((:label "Fix" :prompt "Fix {Test}")))
                         :canvas canvas)
          (agent-ui-test-clear-messages)
          (let ((pdf (with-current-buffer canvas (agent-ui-export-pdf))))
            (should (string-match-p (concat "\\`" (regexp-quote (expand-file-name ".agent-shell/pdf/" dir))
                                            "Claude-[0-9]\\{8\\}-[0-9]\\{6\\}\\.pdf\\'")
                                    pdf))
            (should (file-exists-p pdf))
            (should (equal (butlast (car calls)) (list "rsvg-convert" "-f" "pdf" "-o" pdf)))
            ;; Both its components, without their buttons.
            (dolist (text '("first" "lexer" "passed"))
              (should (string-search (format ">%s<" text) svg-text)))
            (should-not (string-search ">Fix<" svg-text))
            ;; Made in a terminal (a batch Emacs's frame is one), its cells
            ;; a picture's, not the terminal's column and line: its letters
            ;; were 1 pixel.
            (should (string-match-p "<svg [^>]*font-size=\"14\"" svg-text))
            (should (= (agent-ui-test-messages "Agent UI: Claude exported: .*Claude-.*\\.pdf") 1))))
      (kill-buffer canvas)
      (delete-directory dir t))))

(ert-deftest agent-ui-snapshot/a-canvas-s-pdf-named-after-it ()
  "A canvas's PDF named after it, what a file name can't hold a dash."
  (let* ((dir (file-name-as-directory (make-temp-file "canvas-pdf-" t)))
         (canvas (let ((default-directory dir)) (agent-ui-canvas "Claude / ask"))))
    (unwind-protect
        (should (string-match-p "/\\.agent-shell/pdf/Claude-ask-[0-9-]+\\.pdf\\'" (agent-ui-pdf-file canvas)))
      (kill-buffer canvas)
      (delete-directory dir t))))

(ert-deftest agent-ui-snapshot/an-empty-canvas-no-pdf ()
  "A canvas showing nothing: said, no PDF."
  (let* ((dir (file-name-as-directory (make-temp-file "canvas-pdf-" t)))
         (canvas (let ((default-directory dir)) (agent-ui-canvas "Empty"))))
    (unwind-protect
        (cl-letf (((symbol-function 'executable-find) (lambda (name &rest _) (concat "/bin/" name))))
          (with-current-buffer canvas
            (should (string-match-p "Nothing to export"
                                    (cadr (should-error (agent-ui-export-pdf) :type 'user-error)))))
          (should-not (file-exists-p (expand-file-name ".agent-shell/pdf/" dir))))
      (kill-buffer canvas)
      (delete-directory dir t))))

;;; agent-ui-snapshot-tests.el ends here
