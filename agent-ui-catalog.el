;;; agent-ui-catalog.el --- The built-in types, for the agent  -*- lexical-binding: t; -*-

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
  '((activity :name "activity" :doc
           "What one thing is doing now: a script running, an agent at work.\nA header line (a MARK for its state, coloured by MARK-FACE; its OWNER in its\ncolour, by its place in SOURCES as a log's; its LABEL; its DETAIL muted;\nRIGHT at its end: how long it's run), its last SHOW LINES under it on a\nrail, each cut to the width (a log's lines: text, its level found by its\nwords, or {\"text\", \"level\", \"mark\", \"mark-face\"}), EMPTY while it has\nnone, its FOOTER (text, muted, or pieces) closing them."
           :props
           [(:name "label" :kind "string" :doc
                   "What it runs: screenshots.sh, agent build"
                   :default "")
            (:name "mark" :kind "string" :doc
                   "Its state's mark: ● running, ◆ asks you" :default
                   "●")
            (:name "mark-face" :kind "string" :doc
                   "Its mark's face: plain, muted, accent, success, warning, error, bold"
                   :default "accent")
            (:name "owner" :kind "string" :doc
                   "Whose it is (a job, a service): in its colour")
            (:name "sources" :kind "list" :doc
                   "The owners in order: each its colour, as a log's sources")
            (:name "detail" :kind "string" :doc
                   "Muted after its label: step 1 of 2 · try 2")
            (:name "right" :kind "string" :doc
                   "At its header's end: how long it's run")
            (:name "right-face" :kind "string" :doc
                   "Its right's face (default muted)")
            (:name "lines" :kind "any" :doc
                   "Its lines, a log's: text, one per line, or a list (text, or {\"text\", \"level\", \"mark\", \"mark-face\"})"
                   :default "")
            (:name "show" :kind "integer" :doc
                   "How many of its last lines are shown" :default 5)
            (:name "empty" :kind "string" :doc
                   "Said while it has no lines: No output yet.")
            (:name "footer" :kind "any" :doc
                   "Closing its lines, muted: text, or pieces (text or {\"text\", \"face\"})")]
           :example
           (:type "activity" :label "screenshots.sh" :owner "capture"
                  :detail "step 1 of 2" :right "1m 23s" :lines
                  [(:mark "❯" :mark-face "muted" :level "debug" :text
                          ".agent-workflow/scripts/screenshots.sh")
                   "wrote .agent-ui/screens/pane.png"
                   "error: window \"Agent UI: review\" not found"]
                  :footer "the last 3 of 214 lines"))
 (chart :name "chart" :doc
        "A chart of numbers: KIND line (default; several series, each its colour;\nTIMES placing the values on a time axis), bar (a bar per value, LABELS\nnaming them; several series grouped under each label, or STACKED),\nhistogram (its values counted in BINS) or sparkline (one line, the latest\nvalues).  As SVG in a graphic frame, as characters in a terminal.  For a\nlive chart, append values: {\"values\": [42]} (or {\"series\": [{\"name\":\n\"p95\", \"values\": [42]}]}), WINDOW keeping the latest so many."
        :props
        [(:name "kind" :kind "one of: line, bar, histogram, sparkline"
                :doc "line, bar, histogram or sparkline" :default
                "line")
         (:name "values" :kind "list" :doc "The numbers (one series)")
         (:name "series" :kind "list" :doc
                "Several series: [{\"name\": ..., \"values\": [...]}]")
         (:name "labels" :kind "list" :doc
                "Names for the values, in order (x axis; a bar's name)")
         (:name "unit" :kind "string" :doc
                "What the numbers count (ms, MB), after them")
         (:name "min" :kind "number" :doc
                "The lowest the axis shows: bars start at it, but stacked ones (default: the values', bars from 0)")
         (:name "max" :kind "number" :doc
                "The highest the axis shows (default: the values')")
         (:name "height" :kind "integer" :doc
                "A line chart's height, in lines" :default 8)
         (:name "window" :kind "integer" :doc
                "Keep only the latest so many values (a live chart)")
         (:name "stacked" :kind "boolean" :doc
                "Bars of several series end to end, a bar per label (else grouped)")
         (:name "bins" :kind "integer" :doc
                "A histogram's bins (default: from how many values, 5 to 20)")
         (:name "times" :kind "list" :doc
                "Each value's time (ISO 8601, or seconds since 1970): a line chart's time axis")]
        :example
        (:type "chart" :title "p95 latency" :kind "bar" :unit "ms"
               :labels ["mon" "tue" "wed" "thu"] :values
               [120 95 180 60]))
 (choice :name "choice" :doc
         "A question for the user, with options to pick from.\nQUESTION and its OPTIONS (labels, or {\"label\", \"detail\"}), one to pick\n(or several, MULTIPLE), a note if NOTE.  The user picks (RET, a click) and\npresses Answer: \"Answer to choice ID (QUESTION): A, B. Note: ...\" comes\ninto your prompt (sent at once).  Then it shows the answer.  For a decision\nyou need from the user: which approach, approve a plan."
         :props
         [(:name "question" :kind "string" :doc "The question"
                 :required t)
          (:name "options" :kind "list" :doc
                 "The options: labels, or {\"label\": ..., \"detail\": ...}"
                 :required t)
          (:name "multiple" :kind "boolean" :doc
                 "Several can be chosen")
          (:name "note" :kind "boolean" :doc "Let the user add a note")
          (:name "selected" :kind "list" :doc
                 "The options chosen so far (labels): a default, or the user's")
          (:name "note-text" :kind "string" :doc "The user's note")
          (:name "answered" :kind "string" :doc
                 "The answer given (then it can't be changed)")]
         :example
         (:type "choice" :title "Before I go on" :question
                "The checker test expects the old error message. Which fix?"
                :options
                [(:label "Change the test" :detail
                         "keeps the new message")
                 (:label "Revert the message" :detail
                         "as it was before")]
                :note t))
 (code :name "code" :doc
       "A code snippet, highlighted, its lines numbered and linked to its file.\nHighlighted by its LANGUAGE's mode (python, c, rust, emacs-lisp...; else\nFILE's), each line numbered from FROM and linked to FILE (RET opens it\nthere).  CODE, or FILE's lines FROM to TO read as they are now.  MARKS:\n{\"line\", \"kind\", \"note\"}, kind error, warning, change or info, a sign\nin the gutter and the note after the line.  For the line an error is on,\nthe code a change is about."
       :props
       [(:name "code" :kind "string" :doc
               "The code (default: FILE's lines FROM to TO)")
        (:name "file" :kind "file" :doc
               "Its file: lines link there; read if no CODE")
        (:name "from" :kind "integer" :doc "Its first line's number"
               :default 1)
        (:name "to" :kind "integer" :doc
               "With FILE and no CODE: its last line (default FROM + 19)")
        (:name "language" :kind "string" :doc
               "Its language: a mode's name without -mode")
        (:name "marks" :kind "list" :doc
               "Marked lines: {\"line\", \"kind\", \"note\"}")
        (:name "comments" :kind "list" :doc
               "The user's review comments on its lines (c on a line): [{\"line\", \"end\", \"file\", \"text\"}]")
        (:name "answered" :kind "string" :doc
               "The review sent (then it can't be changed)")]
       :example
       (:type "code" :title "Where it fails" :language "c" :from 40
              :code "int parse_expr(Parser *p) {\n  return NULL;\n}"
              :marks
              [(:line 41 :kind "error" :note "never NULL here")]))
 (compare :name "compare" :doc
          "Alternatives side by side, for the user to pick the better one.\nFor when they need showing, not naming (code versions, texts, approaches,\ndiffs): QUESTION and 2 to 4 OPTIONS, each {\"label\", \"component\"} (a\ncomponent of any type, drawn in its column); several picked if MULTIPLE; a\nnote if NOTE.  The user picks and presses Answer: \"Answer to compare ID\n(QUESTION): B. Note: ...\" comes into your prompt (sent at once).  Show it,\nsay so in a line, end your turn."
          :props
          [(:name "question" :kind "string" :doc "The question"
                  :required t)
           (:name "options" :kind "list" :doc
                  "The alternatives: [{\"label\": ..., \"component\": {\"type\": ..., ...}}]"
                  :required t)
           (:name "multiple" :kind "boolean" :doc
                  "Several can be picked")
           (:name "note" :kind "boolean" :doc
                  "Let the user add a note (why)" :default t)
           (:name "selected" :kind "list" :doc
                  "The options picked so far (labels)")
           (:name "note-text" :kind "string" :doc "The user's note")
           (:name "answered" :kind "string" :doc
                  "The answer given (then it can't be changed)")]
          :example
          (:type "compare" :title "Two ways" :question
                 "Which version reads better?" :options
                 [(:label "A: a loop" :component
                          (:type "code" :language "python" :code
                                 "total = 0\nfor x in xs:\n    total += x"))
                  (:label "B: sum" :component
                          (:type "code" :language "python" :code
                                 "total = sum(xs)"))]))
 (confirm :name "confirm" :doc
          "A yes / no gate before something risky: deploying, pushing, deleting data.\nQUESTION, what will happen (DETAILS, lines; or a DIFF), DANGER low or high\n(high: in red, the user types WORD, \"yes\" if none, to proceed).  Proceed\nor Cancel: \"Answer to confirm ID (QUESTION): proceed\" (or cancel) comes as\nyour next prompt, sent at once.  Show it, say so in a line, end your turn;\ndo the risky thing only on proceed."
          :props
          [(:name "question" :kind "string" :doc
                  "The question: what's about to happen" :required t)
           (:name "details" :kind "list" :doc
                  "What will happen: lines of text")
           (:name "diff" :kind "string" :doc
                  "What will change: a unified diff")
           (:name "danger" :kind "one of: low, high" :doc
                  "How risky: high is in red, asks to type the word"
                  :default "low")
           (:name "word" :kind "string" :doc
                  "A word to type to proceed (the branch's name); at high danger \"yes\" if none")
           (:name "proceed" :kind "string" :doc
                  "The Proceed button's label" :default "Proceed")
           (:name "cancel" :kind "string" :doc
                  "The Cancel button's label" :default "Cancel")
           (:name "answered" :kind "string" :doc
                  "The answer given, proceed or cancel (then it can't be changed)")]
          :example
          (:type "confirm" :title "Before I push" :question
                 "Force-push to origin/main?" :details
                 ["Rewrites the last 3 commits"
                  "Others' work on main may be lost"]
                 :danger "high" :word "main"))
 (countdown :name "countdown" :doc
            "Time that matters while waiting, ticking: the time elapsed, or left.\nSINCE a start (the time elapsed: a long job) or UNTIL an end (the time left:\na deploy window, a rate limit's reset), each a timestamp, epoch seconds or\nseconds from now; LABEL; WARN seconds before the end in the warning colour.\nPast the end: \"ended 2m ago\"."
            :props
            [(:name "since" :kind "any" :doc
                    "A start: a timestamp, epoch seconds, or seconds ago")
             (:name "until" :kind "any" :doc
                    "An end: a timestamp, epoch seconds, or seconds from now")
             (:name "label" :kind "string" :doc "What it counts")
             (:name "warn" :kind "number" :doc
                    "Seconds before the end it's in the warning colour")]
            :example
            (:type "countdown" :title "Rate limit" :label "Resets in"
                   :until 252 :warn 60))
 (diff :name "diff" :doc
       "Changes, from a unified diff (git diff's), by file and hunk.\nEach file's lines added and removed counted; added lines green, removed\nred; each line's number in the new file.  RET on a line opens its file\nthere, relative to DIR (your directory).  To follow the work tree: a source\n{\"poll\": \"git diff\", \"every\": 5, \"into\": \"diff\"}.  With ACCEPT,\nchanges you propose: the user accepts or rejects each hunk, and \"Answer to\ndiff ID (QUESTION): accepted: FILE @@ ... @@; ...; rejected: ...\" comes\ninto your prompt; apply the accepted ones."
       :props
       [(:name "diff" :kind "string" :doc
               "The unified diff (git diff's output)" :default "")
        (:name "dir" :kind "file" :doc
               "Where its files are (default: your directory)"
               :default "here")
        (:name "comments" :kind "list" :doc
               "The user's review comments on its lines (c on a line): [{\"line\", \"end\", \"file\", \"text\"}]")
        (:name "accept" :kind "any" :doc
               "Changes you propose, the user accepting or rejecting each hunk: true, or {\"question\": ...}")
        (:name "rejected" :kind "list" :doc
               "The hunks the user rejected: [{\"file\", \"hunk\": N}] (theirs)")
        (:name "answered" :kind "string" :doc
               "The review sent (then it can't be changed)")]
       :example
       (:type "diff" :title "My changes" :diff
              "diff --git a/src/parser.c b/src/parser.c\n--- a/src/parser.c\n+++ b/src/parser.c\n@@ -40,3 +40,3 @@ parse_expr\n   int depth = 0;\n-  return NULL;\n+  return parse_term(p);\n }\n"))
 (files :name "files" :doc
        "Files, each with its state: what you touched, or where the errors are.\nA file is a path, or {\"path\", \"status\", \"added\", \"removed\", \"errors\",\n\"line\", \"note\"}; status changed, added, deleted, renamed, failing,\npassing or none (coloured marks), counts after it.  TREE groups them by\nfolder (RET on a folder folds it).  RET on a file opens it, at its line."
        :props
        [(:name "files" :kind "list" :doc
                "The files: paths, or {\"path\": ..., \"status\": ..., ...}")
         (:name "tree" :kind "boolean" :doc
                "Group them by folder, a tree")
         (:name "folded" :kind "list" :doc
                "The folders folded (the user's)")
         (:name "dir" :kind "file" :doc
                "Where they are (default: your directory)" :default
                "here")
         (:name "select" :kind "any" :doc
                "Ask the user to pick files: {\"question\", \"multiple\", \"note\"} (its answer sent at once); the answer names their paths")
         (:name "selected" :kind "list" :doc
                "The files picked so far (their paths): a default, or the user's")
         (:name "note-text" :kind "string" :doc "The user's note")
         (:name "answered" :kind "string" :doc
                "The answer given (then it can't be changed)")]
        :example
        (:type "files" :title "What I changed" :tree t :files
               [(:path "src/parser.c" :status "changed" :added 12
                       :removed 3)
                (:path "src/lexer.h" :status "added" :added 40)
                (:path "tests/parser_test.c" :status "failing" :errors
                       2 :line 88)]))
 (form :name "form" :doc
       "Several fields the user answers together: a new ticket's details.\nFIELDS, each {\"name\", \"label\", \"type\", \"required\", \"min\", \"max\",\n\"options\", \"placeholder\", \"value\"}, type text (the default), integer,\nnumber (min, max), boolean (yes / no), select (one of its options), file,\ndirectory.  The user fills it in, in a buffer of its own (typed and checked\nas they type), and sends it: \"Answer to form ID (QUESTION): {\\\"name\\\":\nvalue, ...}\" comes into your prompt (sent at once).  Then it shows the\nvalues, answered.  Show it, say so in a line, end your turn."
       :props
       [(:name "question" :kind "string" :doc "What it's for")
        (:name "fields" :kind "list" :doc
               "The fields: {\"name\": ..., \"type\": ..., ...}"
               :required t)
        (:name "values" :kind "any" :doc
               "The values so far, {\"name\": value}: defaults, or the user's")
        (:name "answered" :kind "string" :doc
               "The answer given (then it can't be changed)")]
       :example
       (:type "form" :title "New ticket" :question
              "What should the ticket say?" :fields
              [(:name "title" :label "Title" :required t :value
                      "Fix the parser")
               (:name "priority" :label "Priority" :type "integer"
                      :min 0 :max 4 :value 2)
               (:name "type" :label "Type" :type "select" :options
                      ["bug" "task" "feature"] :value "bug")
               (:name "blocking" :label "Blocking" :type "boolean")]))
 (gauge :name "gauge" :doc
        "One value against its range and thresholds.\nCoverage against a target, a budget used, a latency against an SLO.  VALUE\nof MIN (0) to MAX (100), UNIT, LABEL; THRESHOLDS are zones, each {\"at\",\n\"face\"} colouring from AT up to the next (success, warning, error...);\nTARGET a mark.  A bar in text, an arc in the GUI; several side by side in a\npanel's row."
        :props
        [(:name "value" :kind "number" :doc "The value" :required t)
         (:name "min" :kind "number" :doc "Its range's start" :default
                0)
         (:name "max" :kind "number" :doc "Its range's end" :default
                100)
         (:name "unit" :kind "string" :doc "Its unit: %, ms, MB")
         (:name "label" :kind "string" :doc "What it measures")
         (:name "thresholds" :kind "list" :doc
                "Zones: [{\"at\": 0, \"face\": \"error\"}, {\"at\": 80, \"face\": \"success\"}]")
         (:name "target" :kind "number" :doc
                "A mark: the target, the limit")]
        :example
        (:type "gauge" :title "Coverage" :value 78 :unit "%" :target
               80 :label "lines covered" :thresholds
               [(:at 0 :face "error") (:at 70 :face "warning")
                (:at 80 :face "success")]))
 (graph :name "graph" :doc
        "A graph: nodes and the edges between them, laid out by itself.\nNODES (names, or {\"id\", \"label\", \"status\"}) and EDGES ([from, to], or\n{\"from\", \"to\", \"label\", \"back\", \"line\"}); a node only an edge names\nis one too.  Laid out in layers: boxes and arrows in the GUI (left to right,\nor DIRECTION \"down\"), each node's arrows as text; an edge with BACK true\nreturns to an earlier node, which stays before the one it leaves; one with\nLINE \"dashed\" looks different, for a second kind of edge.  STATUS ok,\nerror, warning, active colours a node.  GROUPS hold nodes, and other groups:\na titled border round them; an edge may go to a group, or to a node in one.\nThe user folds one to a box with its COUNT (RET, a click).  A large one:\nVIEWPORT, so many lines high, where the user moves it and zooms (a drag, a\npinch, Ctrl+wheel or Cmd+wheel on macOS, keys); without it, it's shrunk to\nthe pane, or drawn as text when that's too small to read.  For module\ndependencies, a state machine, a call graph, a flow with sub-flows."
        :props
        [(:name "nodes" :kind "list" :doc
                "The nodes: names, or {\"id\", \"label\", \"status\"}")
         (:name "edges" :kind "list" :doc
                "The edges: [from, to], or {\"from\", \"to\", \"label\", \"back\", \"line\"}; back true: it returns to an earlier node; line: solid (default) or dashed, for a second kind; a group's id is an end too")
         (:name "groups" :kind "list" :doc
                "The groups: {\"id\", \"label\", \"status\", \"count\", \"nodes\", \"groups\"}, nodes as in nodes, groups up to 4 deep; count is said when it's folded")
         (:name "folded" :kind "list" :doc
                "The groups folded, their ids: how they start, then the user's (leave it out of an update)")
         (:name "direction" :kind "one of: right, down" :doc
                "The way it goes: right (default) or down" :default
                "right")
         (:name "viewport" :kind "integer" :doc
                "For a large graph: seen in so many lines, to move and zoom (the GUI's; a terminal's is text)")]
        :example
        (:type "graph" :title "Modules" :nodes
               ["lexer" "parser" (:id "checker" :status "error")
                "codegen"]
               :edges
               [["lexer" "parser"] ["parser" "checker"]
                ["parser" "codegen"] ["checker" "codegen"]]))
 (heatmap :name "heatmap" :doc
          "A grid of cells coloured by their values.\nROWS and COLUMNS (labels), VALUES a row of cells for each row: a number,\ncoloured on a SCALE from the lowest to the highest (\"blue\": low faint,\nhigh strong; \"green-red\": low good, high bad; \"red-green\"), a word\ncoloured by its state (passed, failed, flaky, skipped...; STATES gives\nwords colours of their own), or null.  A legend under it; SVG cells with\ntheir values in the GUI.  COMPACT for many cells: small even ones, a line\na row, their values on hover.  A test's results by OS and version, flaky tests\nby day, durations by job and branch, agents' hours."
          :props
          [(:name "rows" :kind "list" :doc "The rows' labels"
                  :required t)
           (:name "columns" :kind "list" :doc "The columns' labels"
                  :required t)
           (:name "values" :kind "list" :doc
                  "A row of cells for each row: numbers, words, nulls"
                  :required t)
           (:name "scale" :kind "one of: blue, green-red, red-green"
                  :doc "How numbers are coloured" :default "blue")
           (:name "min" :kind "number" :doc
                  "Where the scale starts (default: the lowest value)")
           (:name "max" :kind "number" :doc
                  "Where the scale ends (default: the highest value)")
           (:name "unit" :kind "string" :doc
                  "What the numbers count, in the legend")
           (:name "row-colors" :kind "list" :doc
                  "A colour for each row whose numbers aren't on the scale's, else null: as states' colours")
           (:name "compact" :kind "boolean" :doc
                  "Small even cells, a line a row, nothing in them: their values on hover")
           (:name "help" :kind "list" :doc
                  "Compact: what each cell says on hover, a row of texts (or nulls) for each row")
           (:name "states" :kind "any" :doc
                  "Words' colours, {\"word\": colour}: plain, muted, faint (fainter still), accent, success, warning, error")]
          :example
          (:type "heatmap" :title "Test runs by OS" :rows
                 ["lexer" "parser" "checker"] :columns
                 ["linux" "macos" "windows"] :values
                 [["passed" "passed" "passed"]
                  ["passed" "flaky" "passed"]
                  ["failed" "passed" "skipped"]]))
 (html :name "html" :doc
       "A web page as a card: its title and the start of its text.\nFrom an HTML FILE (relative to your directory) or a URL (its address\nonly).  RET opens it for the user (in the browser, unless Emacs is set\notherwise).  For a report or a page you made, to look at closer."
       :props
       [(:name "file" :kind "file" :doc "An HTML file")
        (:name "url" :kind "string" :doc "A web page's address")
        (:name "lines" :kind "integer" :doc
               "How many lines of its text the card shows" :default 4)]
       :example (:type "html" :file "coverage/index.html" :lines 3))
 (image :name "image" :doc
        "An image, from a file or a URL, shown in a graphic Emacs.\nFILE (PNG, JPEG, GIF, WebP, SVG; an Excalidraw drawing's .excalidraw.svg\ntoo; relative to your directory) or URL (downloaded once, kept), at most\nWIDTH percent of the pane wide and HEIGHT lines high (never above its own\nsize); in a terminal, a line naming it.  RET opens it."
        :props
        [(:name "file" :kind "file" :doc
                "The image file (or give url)")
         (:name "url" :kind "string" :doc
                "The image's web address, http(s) (or give file)")
         (:name "alt" :kind "string" :doc
                "What it shows (said under it; a terminal's only text)")
         (:name "width" :kind "integer" :doc
                "At most this percentage of the pane's width" :default
                100)
         (:name "height" :kind "integer" :doc
                "At most so many lines high" :default 20)]
        :example
        (:type "image" :title "The login page" :file
               "screenshots/login.png" :alt "After the fix" :width 60))
 (log :name "log" :doc
      "Lines of output, each coloured by its level, errors and warnings counted.\nA line's level is found by its words (error, fatal, panic, failed; warn;\ninfo; debug, trace) or given as {\"level\", \"text\"}, by the same words,\ncase aside: warn, WARNING, fatal, trace...  Errors and warnings are counted\nabove, the last SHOW shown (KEEP kept).  LINES is text (a line each) or a\nlist.  A line in columns: its time (muted, shown when it changes), its mark\n(coloured by mark-face), its source (a job, a service: each its colour),\nits text (pieces, each text or {\"text\", \"face\"}), indented, its right\n(muted, at its end: how long it took); {\"gap\": \"17m\"} a pause.  Follow a\nlog as it grows with a source: {\"file\": \"app.log\", \"from\": \"end\",\n\"into\": \"lines\"}; append adds lines (and replaces its right)."
      :props
      [(:name "lines" :kind "any" :doc
              "The lines: text, one per line, or a list (text, {\"level\", \"text\"}, or a line in columns: {\"time\", \"mark\", \"mark-face\", \"source\", \"text\", \"right\", \"indent\", \"level\"}; {\"gap\": \"17m\"} a pause)"
              :default "")
       (:name "show" :kind "integer" :doc
              "How many of the last lines are shown" :default 15)
       (:name "keep" :kind "integer" :doc
              "How many lines are kept (counted)" :default 1000)
       (:name "unit" :kind "string" :doc
              "What a line is, counted above them (event: 12 events)"
              :default "line")
       (:name "right" :kind "string" :doc
              "Muted at the counts line's end (its span: 16:22 – 17:24)")
       (:name "sources" :kind "list" :doc
              "Its lines' sources in order: each its colour, their column as wide as the widest")]
      :example
      (:type "log" :title "server.log" :lines
             "12:01:03 INFO  listening on :8080\n12:01:07 WARN  slow query: 1.2s\n12:01:09 ERROR db: connection refused"))
 (markdown :name "markdown" :doc
           "Markdown, drawn as your replies are in your session.\nHeadings, bold, italic, inline code, lists, task lists, tables, fenced code\nhighlighted by its language, links, ```mermaid blocks drawn as diagrams.\nFor notes, summaries, a plan that stays in view while the conversation\nscrolls.  Images in it show as their text."
           :props
           [(:name "markdown" :kind "string" :doc "The Markdown"
                   :required t)]
           :example
           (:type "markdown" :id "plan" :title "Plan" :markdown
                  "1. **Parse** the config\n2. Check it against `schema.json`\n3. Write the report"))
 (math :name "math" :doc
       "Formulas typeset: LaTeX math, an image in the GUI.\nTEX, without $ or \\[; DISPLAY block (on its own, larger; the default) or\ninline.  An image in the GUI (MathJax or LaTeX, if installed), Unicode where\nsimple or the source in a terminal."
       :props
       [(:name "tex" :kind "string" :doc
               "The formula, LaTeX math: \\\\frac{a}{b}, \\\\sum_{i=1}^n"
               :required t)
        (:name "display" :kind "one of: block, inline" :doc
               "On its own, larger (block), or as in a sentence"
               :default "block")]
       :example
       (:type "math" :title "Gauss" :tex
              "\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}"))
 (mermaid :name "mermaid" :doc
          "A Mermaid diagram, drawn as an image in the GUI.\nDIAGRAM in Mermaid's syntax (flowchart, sequence, state, class, ER, Gantt,\nmind map...).  For a diagram that stays in view and changes as work goes on:\nan update with a new diagram draws it anew.  An image in the GUI, in the\ntheme's colours (mmdc, if installed); its source in a terminal."
          :props
          [(:name "diagram" :kind "string" :doc
                  "The diagram, in Mermaid's syntax: flowchart LR; build --> test"
                  :required t)]
          :example
          (:type "mermaid" :title "Release" :diagram
                 "flowchart LR\n    build --> test --> deploy"))
 (panel :name "panel" :doc
        "Components laid out together, as a row or a column, in a border.\nCHILDREN, ordinary components (each its type, title, id), as a ROW (side by\nside, each its share of the width, WEIGHTS equal by default; a │ between\nthem, a blank between boxes: panels with their own border) or a COLUMN\n(DIVIDERS: a line across between them), in a BORDER, its title in its top\nborder.  Panels nest (rows of columns, columns of rows).  A row too narrow\n(under MIN-WIDTH a child) stacks its children."
        :props
        [(:name "children" :kind "list" :doc
                "The components: {\"type\": ..., \"id\": ..., ...}")
         (:name "layout" :kind "one of: row, column" :doc
                "Side by side (row) or one under another (column)"
                :default "column")
         (:name "weights" :kind "list" :doc
                "Each child's share of a row's width (default: equal)")
         (:name "border" :kind "boolean" :doc "A border around it"
                :default t)
         (:name "dividers" :kind "boolean" :doc
                "A line across between its children, one under another")
         (:name "min-width" :kind "integer" :doc
                "The narrowest a child of a row may be before it stacks"
                :default 24)]
        :example
        (:type "panel" :title "Release" :layout "row" :children
               [(:id "build" :type "progress" :title "Build" :value 8
                     :max 12)
                (:id "tests" :type "table" :title "Tests" :columns
                     ["Test" "Result"] :rows
                     [["lexer" "passed"] ["parser" "failed"]])]))
 (progress :name "progress" :doc
           "A progress bar: VALUE of MAX, with a LABEL saying what's being done.\nWithout MAX, no end is known: a block goes to and fro while it's running.\nSTATUS done or failed colours it and stops it.  On a canvas, its values\nover time give its rate and, with MAX, the time left; values minutes apart\n(work items, one by one), a line under it: the time elapsed (since its\nfirst value, or STARTED), the time an item takes, the time left and when\nit should end."
           :props
           [(:name "value" :kind "number" :doc "Done so far" :default
                   0)
            (:name "max" :kind "number" :doc
                   "The total; none: no end known")
            (:name "label" :kind "string" :doc
                   "What's being done now, after the bar (under it, wrapped, if too long)")
            (:name "unit" :kind "string" :doc
                   "What VALUE counts (files, MB, bugs), after it")
            (:name "status" :kind "one of: running, done, failed" :doc
                   "running; done or failed colour it and stop it"
                   :default "running")
            (:name "started" :kind "any" :doc
                   "When the work began, if before the bar: a timestamp, epoch seconds, or seconds ago")
            (:name "times" :kind "any" :doc
                   "Noted by the canvas from your updates, kept with it (don't give it)")
            (:name "pie" :kind "boolean" :doc
                   "Drawn small: a pie, its counts and label on one line (a panel's corner; a long label wrapped under it)")]
           :example
           (:type "progress" :title "Build" :value 7 :max 12 :label
                  "linking"))
 (rank :name "rank" :doc
       "The user puts ITEMS in order (priorities, the order to do things in):\nlabels, or {\"label\", \"detail\"}; a note if NOTE.  They move items (M-up /\nM-down) and press Answer: \"Answer to rank ID (QUESTION): in this order: C, A,\nB. Note: ...\" comes into your prompt (sent at once).  Then it shows\nthe order.  Show it, say so in a line, end your turn."
       :props
       [(:name "question" :kind "string" :doc
               "The question: what to order, by what" :required t)
        (:name "items" :kind "list" :doc
               "The items, in your order: labels, or {\"label\": ..., \"detail\": ...}"
               :required t)
        (:name "note" :kind "boolean" :doc "Let the user add a note")
        (:name "order" :kind "list" :doc
               "The user's order so far (labels)")
        (:name "note-text" :kind "string" :doc "The user's note")
        (:name "answered" :kind "string" :doc
               "The answer given (then it can't be changed)")]
       :example
       (:type "rank" :title "Priorities" :question
              "What should I do first?" :items
              [(:label "Fix the parser" :detail "the root cause")
               "Update the docs" "Release"]))
 (slider :name "slider" :doc
         "A number the user tunes in a range: a threshold, a timeout, a count.\nLABEL, MIN, MAX, STEP, UNIT, VALUE (where it starts).  They move the knob\nand press Set: \"Answer to slider ID (LABEL): 42 ms\" comes into your prompt\n(at once).  LIVE: each value, once the knob rests, comes as \"Slider ID\n(LABEL) set to 42 ms\", no Set: for something you redraw from it.\nHANDLER: each value calls that Emacs Lisp function as the knob moves, no\nSet, nothing sent to you: for something in Emacs it controls."
         :props
         [(:name "label" :kind "string" :doc "What it sets")
          (:name "min" :kind "number" :doc "Its lowest value"
                 :required t)
          (:name "max" :kind "number" :doc "Its highest value"
                 :required t)
          (:name "step" :kind "number" :doc
                 "How much a step moves it (default 1)")
          (:name "unit" :kind "string" :doc
                 "Its unit, after the value (ms, %)")
          (:name "value" :kind "number" :doc
                 "Its value: where it starts, then the user's")
          (:name "live" :kind "boolean" :doc
                 "Send each value once the knob rests (no Set)")
          (:name "handler" :kind "string" :doc
                 "The name of an Emacs Lisp handler called with each value: live, nothing sent")
          (:name "answered" :kind "string" :doc
                 "The value set (then it can't be changed)")]
         :example
         (:type "slider" :title "Before I retry" :label "Timeout" :min
                0 :max 120 :step 5 :unit "s" :value 30))
 (stats :name "stats" :doc
        "A row of figures, each with its change: the summary at the top of a canvas.\nA figure is {\"label\", \"value\", \"unit\", \"change\", \"good\"}: CHANGE a\nnumber (▲ or ▼ with it) or text; GOOD \"up\" (default: a rise is good,\ngreen), \"down\" (a rise is bad, red) or \"none\"; FACE the value's colour:\naccent, success, warning, error, muted (a state, a figure past its limit).\nTiles in the GUI; side by side, wrapping, as text."
        :props
        [(:name "figures" :kind "list" :doc
                "The figures: {\"label\", \"value\", \"unit\", \"change\", \"good\", \"face\"}")]
        :example
        (:type "stats" :figures
               [(:label "Coverage" :value 87.1 :unit "%" :change 2.3)
                (:label "Tests" :value 412 :change "all pass")
                (:label "Build" :value 29 :unit "s" :change -12 :good
                        "down")]))
 (steps :name "steps" :doc
        "A checklist whose steps change state as work goes on.\nA step is a name (pending), or {\"name\", \"status\", \"detail\", \"seconds\",\n\"steps\"}: status one of pending, running (a spinner), waiting (◆: for the\nuser, timed as running), done, failed, skipped; detail a note after it;\nseconds how long it took (else timed from running to done); steps its own,\ndrawn under it; body what it unfolds to (Markdown: RET on it, folded until\nthen).  Appending a step whose name is there changes it in its place:\nappend {\"steps\": [{\"name\": \"Build\", \"status\": \"done\"}]}; with\n\"parent\": \"Build\", among that step's own.  With APPROVE, a plan the user\napproves first (dropping, rewording steps): \"Answer to steps ID (QUESTION):\napproved: 1. A; 2. B (edited, was: X). Dropped: C. Note: ...\" (or\nrejected) comes into your prompt; the steps are then the approved ones, and\nthe plan may close (as every question answered): to tick them, show them\nagain, without APPROVE."
        :props
        [(:name "steps" :kind "list" :doc "The steps, in order")
         (:name "approve" :kind "any" :doc
                "A plan for the user to approve first: true, or {\"question\": ...}")
         (:name "open" :kind "list" :doc
                "The steps unfolded, their names (the user's: RET on a step with a body)")
         (:name "dropped" :kind "list" :doc
                "The steps the user dropped (theirs)")
         (:name "edits" :kind "list" :doc
                "The steps the user reworded, {\"name\": ..., \"text\": ...} (theirs)")
         (:name "note-text" :kind "string" :doc "The user's note")
         (:name "answered" :kind "string" :doc
                "approved or rejected (then it can't be changed)")]
        :example
        (:type "steps" :title "Release" :steps
               [(:name "Run the tests" :status "done" :detail
                       "412 passed" :seconds 41)
                (:name "Build the release" :status "running" :steps
                       [(:name "compile" :status "done" :seconds 8)
                        (:name "link" :status "running")])
                "Publish"]))
 (table :name "table" :doc
        "A table: COLUMNS (their names) and ROWS, fitting the width.\nROWS are arrays of cells: text, numbers, true, false, null; a cell too long\nfor its column is wrapped onto more lines in it; cells reading passed,\nfailed, running, pending... are coloured.  With KEY (a column's index or\nname), appending a row whose key is there replaces that row: append\n{\"rows\": [[\"parser\", \"failed\", \"1.2s\"]]}.  SORT orders its rows by a\ncolumn (DESCENDING the other way); ROW-ACTIONS are buttons on each row\nputting a prompt with its cells into the session's prompt; ROW-OPEN makes\nthe row itself one (a commit's line opening it); a cell can be one too,\n{\"button\": \"Plan it\", \"prompt\": \"Plan {Name}\"}: a column of buttons,\nunder its header; or a list of them, side by side in their column (a row's\nShow, Comment, Dismiss).  SELECT asks the user to pick rows (which to\nfix): marks before them, Send puts \"Answer to ID (QUESTION): their keys\"\ninto your prompt.  FILL makes it as wide as its width (a panel's border\nreached): true spreads the room over its columns, a column takes it all."
        :props
        [(:name "columns" :kind "list" :doc
                "The columns' names (all \"\": no header, the rows alone)"
                :required t)
         (:name "rows" :kind "list" :doc
                "The rows, each an array of cells: text, a number, true, false, null, a button {\"button\": its label, \"prompt\", \"submit\", \"help\"}, the prompt's {Column} its row's cell, or a list of buttons (6 at most), side by side in their column")
         (:name "key" :kind "any" :doc
                "The column (index from 0, or name) whose cell identifies a row")
         (:name "align" :kind "list" :doc
                "Each column's alignment: left, right, center (numbers: right)")
         (:name "sort" :kind "any" :doc
                "The column (index from 0, or name) its rows are sorted by (s on a column in the canvas)")
         (:name "descending" :kind "boolean" :doc
                "Sorted the other way: largest first")
         (:name "row-actions" :kind "list" :doc
                "Buttons on each row: [{\"label\", \"prompt\", \"submit\"}], the prompt's {Column} its cell, {row} all")
         (:name "nowrap" :kind "boolean" :doc
                "Each row a line: a cell too wide cut, …, not wrapped")
         (:name "fill" :kind "any" :doc
                "As wide as its width, a panel's border reached: true spreads the room left over its columns; a column (index from 0, or name) takes it all")
         (:name "row-open" :kind "any" :doc
                "The row itself a button (RET or a click on it): {\"prompt\", \"submit\", \"help\"}, the prompt's {Column} (or {0}, by its index) its cell")
         (:name "select" :kind "any" :doc
                "Ask the user to pick rows: {\"question\", \"multiple\", \"note\"} (its answer sent at once); the answer names their KEY cells (else the first; a row whose cell another's is too, by its cells)")
         (:name "selected" :kind "list" :doc
                "The rows picked so far (their key cells): a default, or the user's")
         (:name "note-text" :kind "string" :doc "The user's note")
         (:name "answered" :kind "string" :doc
                "The answer given (then it can't be changed)")]
        :example
        (:type "table" :title "Tests" :columns
               ["Test" "Result" "Time"] :key 0 :rows
               [["lexer" "passed" "0.4s"] ["parser" "running" :null]]))
 (tags :name "tags" :doc
       "A row of chips: a project's labels, a run's statuses, the filters in use.\nTAGS, labels or {\"label\", \"face\" (muted, success, warning, error,\naccent), \"color\", \"count\", \"prompt\"}.  A chip with a prompt is a button\nputting it into your prompt.  Append a tag whose label is there to change\nit (its count).  With SELECT, the user picks chips (labels to apply,\nplatforms to build for): \"Answer to ID (QUESTION): bug, docs\" comes into\nyour prompt."
       :props
       [(:name "tags" :kind "list" :doc
               "The chips: labels, or {\"label\": ..., \"face\": ..., \"count\": ...}")
        (:name "select" :kind "any" :doc
               "Ask the user to pick chips: {\"question\", \"multiple\", \"note\"} (its answer sent at once); the answer names their labels")
        (:name "selected" :kind "list" :doc
               "The chips picked so far (labels): a default, or the user's")
        (:name "note-text" :kind "string" :doc "The user's note")
        (:name "answered" :kind "string" :doc
               "The answer given (then it can't be changed)")]
       :example
       (:type "tags" :title "Labels" :tags
              [(:label "bug" :face "error" :count 12)
               (:label "feature" :face "success" :count 4)
               (:label "agent-ui" :count 31)
               (:label "P1" :face "warning" :count 2)
               (:label "docs" :face "muted")]))
 (text :name "text" :doc
       "Plain text, its lines wrapped to the width: a note, a result, a status.\nFACE says what it is: plain, muted (secondary), success, warning, error.\nFor formatting (headings, lists, code), use markdown."
       :props
       [(:name "text" :kind "string" :doc "The text; newlines kept"
               :required t)
        (:name "face" :kind
               "one of: plain, muted, success, warning, error" :doc
               "What it is, its colour" :default "plain")]
       :example
       (:type "text" :id "status" :text "All 412 tests pass." :face
              "success"))
 (timeline :name "timeline" :doc
           "Tasks as bars on a time axis: CI jobs, test shards, a trace's spans.\nA task is {\"name\", \"start\", \"end\" or \"duration\", \"status\"}, START\nand END seconds or timestamps; a task without END nor DURATION runs until\nnow (with timestamps, growing).  STATUS running, done, failed or queued\ncolours it.  Update or append tasks as they go."
           :props
           [(:name "tasks" :kind "list" :doc
                   "The tasks: {\"name\", \"start\", \"end\", \"duration\", \"status\"}")]
           :example
           (:type "timeline" :title "CI" :tasks
                  [(:name "build" :start 0 :duration 8)
                   (:name "test-1" :start 8 :duration 14)
                   (:name "test-2" :start 8 :duration 11 :status
                          "failed")
                   (:name "deploy" :start 22 :duration 4 :status
                          "queued")]))
 (todo :name "todo" :doc
       "A checklist you and the user both tick: a plan you work through together.\nITEMS, labels or {\"label\", \"done\"}.  The user ticks them too and adds\nsome; Send puts their changes into your prompt: \"Changes to todo ID by the\nuser: done: A; not done: B; added: C.\" (sent at once).  Tick one by\nappending it: {\"items\": [{\"label\": \"Write the tests\", \"done\": true}]};\na new label adds it."
       :props
       [(:name "items" :kind "list" :doc
               "The items: labels, or {\"label\": ..., \"done\": true}")
        (:name "changes" :kind "list" :doc
               "The user's changes not sent yet (theirs)")]
       :example
       (:type "todo" :title "The fix" :items
              [(:label "Reproduce the bug" :done t)
               (:label "Write a failing test" :done t :by "user")
               "Fix the parser"
               (:label "Check Windows paths" :added t)])))
  "The built-in types' entries in the catalog, by name: ((NAME . ENTRY)...).
Each ENTRY as `agent-ui-catalog-entry' makes it, its type's file loaded.")

(provide 'agent-ui-catalog)

;;; agent-ui-catalog.el ends here
