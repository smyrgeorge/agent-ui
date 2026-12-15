;;; agent-ui-html-tests.el --- Tests for Agent UI: the html component  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-html.el: the html component, drawn as text at a width and in the
;; GUI, checked (what's wrong said), changed; its example right.

;;; Code:

(require 'agent-ui-components-test-helper)

(defun agent-ui-test-aue-html (html)
  (let ((file (make-temp-file (agent-ui-test-tmp-file "page-") nil ".html")))
    (with-temp-file file (insert html))
    file))

(ert-deftest agent-ui-components/html ()
  (let* ((file (agent-ui-test-aue-html "<html><head><title>Coverage &amp; report</title>
<style>p { color: red }</style></head><body><h1>Coverage: 87%</h1>
<p>Lines covered: <b>4,120</b> of&nbsp;4,735.</p><script>alert('x')</script>
<!-- a comment --><ul><li>parser.c 92%</li><li>lexer.c 78%</li></ul></body></html>"))
         (opened nil)
         (agent-ui-open-page-function (lambda (p) (setq opened p)))
         (component (list :type "html" :file file :lines 3))
         (text (agent-ui-render component (agent-ui-context :width 300))))
    (should (equal (substring-no-properties text)
                   (concat "◫ Coverage & report\n" (abbreviate-file-name file) "\n"
                           "Coverage: 87%\nLines covered: 4,120 of 4,735.\nparser.c 92%")))
    ;; Its title opens it.
    (funcall (get-text-property 2 'agent-ui-action text))
    (should (equal opened file)))
  ;; A URL: its address.
  (should (equal (agent-ui-test-aue-draw '(:type "html" :url "https://example.com/report"))
                 "◫ https://example.com/report\nhttps://example.com/report"))
  (should (string-suffix-p "(not found)" (agent-ui-test-aue-draw '(:type "html" :file "/no/page.html"))))
  (should (string-match-p "give a file or a url" (agent-ui-test-aue-error '(:type "html"))))
  (should (string-match-p "give a file or a url" (agent-ui-test-aue-error '(:type "html" :file "a" :url "b")))))

;; doom-nwj.82
(ert-deftest agent-ui-components/html-entities-once ()
  "An HTML card reads its entities once (&amp;lt; is &lt;: it was <), the
numeric ones and the common named ones (&mdash; &#8212; were kept as
they were), and its title on one line (it kept its newlines)."
  (let ((file (agent-ui-test-aue-html "<html><head><title>Code coverage report for
     src/parser</title></head><body>
<p>Write &amp;lt;b&amp;gt; here; &amp;amp; is; &mdash; &#8212; &#x2014;</p>
<p>&ldquo;Done&rdquo;&hellip; &copy; 2026 &unknown; &#0; &lt;tag&gt;</p></body></html>")))
    (should (equal (agent-ui-test-aue-draw (list :type "html" :file file :lines 2) :width 300)
                   (concat "◫ Code coverage report for src/parser\n" (abbreviate-file-name file) "\n"
                           "Write &lt;b&gt; here; &amp; is; — — —\n"
                           "“Done”… © 2026 &unknown; &#0; <tag>")))
    (should (equal (agent-ui-html--entities "&AMP; &amp;amp; &#65;&#x42;") "&AMP; &amp; AB"))))

;; doom-ht6.118
(ert-deftest agent-ui-components/html-big-blocks ()
  "An HTML card with a script or a style block of a few hundred KB (a
self-contained report) shows its title and text (the regexp matcher's stack
overflowed on them)."
  (let ((code (apply #'concat (make-list 40000 "var a = 1;\n"))))
    (dolist (html (list (concat "<html><head><title>Run report</title><style>" code
                                "</style></head><body><h1>Passed: 12</h1>\n<p>Failed: 0</p></body></html>")
                        (concat "<html><head><title>Run report</title></head><body><h1>Passed: 12</h1>"
                                "<SCRIPT type=\"module\">" code "</Script><p>Failed: 0</p></body></html>")))
      (let ((file (agent-ui-test-aue-html html)))
        (should (equal (agent-ui-test-aue-draw (list :type "html" :file file) :width 300)
                       (concat "◫ Run report\n" (abbreviate-file-name file) "\n"
                               "Passed: 12\nFailed: 0")))))))

;; doom-ht6.118
(ert-deftest agent-ui-components/html-unterminated-blocks ()
  "An HTML card whose script, comment or title the read cut before its close
shows the text before it: the block runs to the end, the title is the file's
name (the regexp matcher's stack overflowed on them)."
  (let ((code (apply #'concat (make-list 60000 "var a = 1;\n"))))
    (dolist (html (list (concat "<html><head><title>Run report</title></head><body>"
                                "<p>Passed: 12</p><script>" code)
                        (concat "<html><head><title>Run report</title></head><body>"
                                "<p>Passed: 12</p><!-- " code)))
      (let ((file (agent-ui-test-aue-html html)))
        (should (equal (agent-ui-test-aue-draw (list :type "html" :file file) :width 300)
                       (concat "◫ Run report\n" (abbreviate-file-name file) "\n" "Passed: 12")))))
    (let ((file (agent-ui-test-aue-html
                 (concat "<html><head><title>Run report<script>" (substring code 0 400000)
                         "</script></head><body><p>Passed: 12</p>"))))
      (should (equal (agent-ui-test-aue-draw (list :type "html" :file file) :width 300)
                     (concat "◫ " (file-name-nondirectory file) "\n" (abbreviate-file-name file) "\n"
                             "Passed: 12"))))))

;; doom-ijuj.20
(ert-deftest agent-ui-components/html-read-once ()
  "An HTML card's page is read once while its file stays as it is: a page
of 400 KB was read and its tags taken out each time it was drawn.  Its
file changed: read again."
  (let ((agent-ui-html--pages (agent-ui--cache 16))
        (file (agent-ui-test-aue-html "<html><head><title>One</title></head><body><p>First</p></body></html>"))
        (read 0))
    (cl-letf* ((text-of (symbol-function 'agent-ui-html--text-of))
               ((symbol-function 'agent-ui-html--text-of)
                (lambda (html) (cl-incf read) (funcall text-of html))))
      (dotimes (_ 2)
        (should (equal (agent-ui-test-aue-draw (list :type "html" :file file) :width 300)
                       (concat "◫ One\n" (abbreviate-file-name file) "\nFirst"))))
      (should (= read 1))
      (with-temp-file file
        (insert "<html><head><title>Two</title></head><body><p>Second</p></body></html>"))
      (set-file-times file (time-add (current-time) 10))
      (should (equal (agent-ui-test-aue-draw (list :type "html" :file file) :width 300)
                     (concat "◫ Two\n" (abbreviate-file-name file) "\nSecond")))
      (should (= read 2)))))

;; doom-ijuj.20
(ert-deftest agent-ui-components/html-wraps-what-it-shows ()
  "An HTML card wraps only the start of its page's text, what its lines
can hold (a page's text of 400 KB was wrapped whole for 4 lines), and
shows what wrapping it whole would: many paragraphs, one of thousands
of words, one of wide characters with no space."
  (let ((texts (list (mapconcat (lambda (i) (format "Paragraph %d has a few words in it." i))
                                (number-sequence 1 2000) "\n")
                     (mapconcat (lambda (i) (format "word%d" i)) (number-sequence 1 8000) " ")
                     (concat "短い" (make-string 3000 ?字) "\nnext")
                     "One two three\nFour")))
    (dolist (text texts)
      (dolist (lines '(0 1 4 12))
        (dolist (width '(8 40))
          (should (equal (agent-ui-html--start text width lines)
                         (string-join (seq-take (split-string (agent-ui-wrap text width) "\n") lines) "\n"))))))
    (should (equal (agent-ui-html--start "One two three\nFour" 8 2) "One two\nthree"))
    ;; Drawn as a card: its start alone wrapped.
    (let ((file (agent-ui-test-aue-html (concat "<html><body><p>" (string-join texts "</p><p>") "</p></body></html>")))
          (wrapped 0))
      (cl-letf* ((wrap (symbol-function 'agent-ui-wrap))
                 ((symbol-function 'agent-ui-wrap)
                  (lambda (string width)
                    (setq wrapped (max wrapped (length string)))
                    (funcall wrap string width))))
        (should (string-suffix-p "\nParagraph 1 has a few words in it.\nParagraph 2 has a few words in it."
                                 (agent-ui-test-aue-draw (list :type "html" :file file :lines 2)))))
      (should (< 0 wrapped 1000)))))

;;; agent-ui-html-tests.el ends here
