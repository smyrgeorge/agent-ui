;;; agent-ui-timeline.el --- The timeline component  -*- lexical-binding: t; -*-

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

;; Agent UI's timeline: tasks as bars on a time axis.
;;
;; A task: {"name", "start", "end" or "duration", "status"}: START and END
;; seconds (from any origin), or timestamps (2026-11-09T12:01:00Z, as date
;; parses them); a task without END nor DURATION runs, until now (with
;; timestamps: growing, redrawn as it grows by a pixel, on an axis to a
;; round time past now).  STATUS running, done, failed, queued
;; colours it (as text, a failed one's time marked ✗ too, a queued one's bar
;; ░).  Text: blocks per slice of time, a scale under them; GUI: SVG.
;; For CI jobs, parallel test shards, a trace's spans.
;;
;;   build   ████████                      8s
;;   test-1          ██████████████        14s ✗
;;   test-2          ████████████▒▒▒       running
;;           0s                 12s        24s

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(autoload 'iso8601-parse "iso8601")
(autoload 'svg-create "svg")
(autoload 'svg-rectangle "svg")
(require 'agent-ui-core)
(require 'agent-ui-chart)

(defconst agent-ui-timeline--statuses
  '((done agent-ui-success) (running agent-ui-accent) (failed agent-ui-error) (queued agent-ui-muted))
  "Each status's face, as the other components colour it.
A checklist's step, a graph's node: running blue, done green (running
was yellow, the colour of what needs you; done blue).")

(defun agent-ui-timeline--zero (end)
  "The scale's start, in the unit of its END label: 0ms or 0s."
  (if (string-suffix-p "ms" end) "0ms" "0s"))

(defun agent-ui-timeline--time (value)
  "VALUE, seconds or a timestamp, as seconds (a float); nil if neither.
An ISO 8601 timestamp keeps its fraction of a second (21:17:49.461Z), which
`date-to-time' drops (a task of 690 ms drawn as 1 s); another, RFC 822's
\(`agent-ui-time-seconds')."
  (cond ((numberp value) (float value))
        ((stringp value) (agent-ui-time-seconds value))))

(defun agent-ui-timeline--check (props)
  "Signal an error unless PROPS describe a valid timeline."
  (let ((tasks (cl-loop for task in (plist-get props :tasks)
                        for i from 1
                        collect
                        (progn
                          (unless (agent-ui--plist-p task)
                            (agent-ui--fail "timeline: task %d must be {\"name\": ..., \"start\": ...}" i))
                          (cl-loop for (k _) on task by #'cddr
                                   unless (memq k '(:name :start :end :duration :status))
                                   do (agent-ui--fail "timeline: task %d has %s: a task has name, start, end, duration, status"
                                                      i (agent-ui--show-value (substring (symbol-name k) 1))))
                          (unless (stringp (plist-get task :name))
                            (agent-ui--fail "timeline: task %d has no name" i))
                          (let ((start (agent-ui-timeline--time (plist-get task :start)))
                                (end (and (plist-get task :end) (agent-ui-timeline--time (plist-get task :end))))
                                (duration (plist-get task :duration))
                                (status (let ((s (plist-get task :status))) (if (stringp s) (intern-soft s) s))))
                            (unless start
                              (agent-ui--fail "timeline: task %d's start must be seconds or a timestamp" i))
                            (when (and (plist-get task :end) (not end))
                              (agent-ui--fail "timeline: task %d's end must be seconds or a timestamp" i))
                            (when (and duration (not (and (numberp duration) (>= duration 0))))
                              (agent-ui--fail "timeline: task %d's duration must be seconds" i))
                            (when (and (plist-get task :end)
                                       (not (eq (stringp (plist-get task :start)) (stringp (plist-get task :end)))))
                              (agent-ui--fail "timeline: task %d's start and end must both be seconds or both timestamps" i))
                            (when (and end (< end start))
                              (agent-ui--fail "timeline: task %d ends before it starts" i))
                            (when (and (plist-get task :status) (not (assq status agent-ui-timeline--statuses)))
                              (agent-ui--fail "timeline: task %d's status is running, done, failed or queued" i))
                            (list :name (plist-get task :name) :start start
                                  :end (or end (and duration (+ start duration)))
                                  :stamped (stringp (plist-get task :start))
                                  :status (or status (if (or end duration) 'done 'running))))))))
    ;; Seconds and timestamps together made nonsense (an axis of 249209h).
    (when (and (seq-some (lambda (task) (plist-get task :stamped)) tasks)
               (seq-some (lambda (task) (not (plist-get task :stamped))) tasks))
      (agent-ui--fail "timeline: tasks must all use seconds or all timestamps"))
    (plist-put props :tasks tasks)))

(defun agent-ui-timeline--step (from now)
  "The step the clock moves by, at NOW, on an axis from FROM: 1 s, 10 s, ...
A ten-thousandth of the axis at most, so a bar grows by less than a pixel
at a time (its end at the float clock: a new drawing every frame)."
  (let ((step 1))
    (while (>= (- now from) (* 10000 step))
      (setq step (* 10 step)))
    step))

(defun agent-ui-timeline--now (from)
  "The clock now, for an axis from FROM: in whole seconds, or tens, ...
See `agent-ui-timeline--step'."
  (let* ((now (funcall agent-ui-clock))
         (step (agent-ui-timeline--step from now)))
    (* step (ffloor (/ (float now) step)))))

(defun agent-ui-timeline--wait (props)
  "Seconds PROPS' timeline stays as it's drawn now, or nil (its :animated).
A task given timestamps running: until the clock's next step on its axis
\(`agent-ui-timeline--now': the next second, or ten).  None: nil."
  (when-let* ((tasks (plist-get props :tasks))
              ((seq-some (lambda (task) (and (eq (plist-get task :status) 'running) (plist-get task :stamped)))
                         tasks)))
    (let* ((now (funcall agent-ui-clock))
           (step (agent-ui-timeline--step (apply #'min (mapcar (lambda (task) (plist-get task :start)) tasks))
                                          now)))
      (- (* step (1+ (ffloor (/ (float now) step)))) now))))

(defconst agent-ui-timeline--lengths
  '(1 2 4 6 8 10 12 16 20 30 40 60 90 120 180 240 360 480 600 900 1200 1800 2400 3600
    5400 7200 10800 14400 21600 28800 43200 86400)
  "The lengths of a running timeline's axis, in seconds, a second to a day.
Each half of it shown whole too, the middle of its scale as text: 16 s,
not 15 (7.5 s shown 8s).")

(defun agent-ui-timeline--length (seconds)
  "The length of a running timeline's axis holding SECONDS: 40 for 31.
The first of `agent-ui-timeline--lengths' as long; past a day, a day
doubled until it is: 172800 for 100000."
  (or (seq-find (lambda (length) (>= length seconds)) agent-ui-timeline--lengths)
      (let ((length 86400))
        (while (< length seconds)
          (setq length (* 2 length)))
        length)))

(defun agent-ui-timeline--span (props &optional units)
  "The (FROM TO NOW CLOCK) of PROPS' tasks: their axis, bars' end, the time.
While a task given timestamps runs (no end): CLOCK the clock, in whole
seconds (`agent-ui-timeline--now'), and TO past it, the axis's length
rounded up (`agent-ui-timeline--length'): (0 40 31 31) at 31 s, the same
TO until 40 s, the running bars alone growing on it (it ended at the
clock, every bar moving each second).  NOW, where bars with no end end:
CLOCK, or with UNITS (the bars' width in pixels, or columns as text) the
last of those CLOCK reached, the same until the next (on an axis of
30 min 344 pixels wide, 5 s).  Else NOW, TO and CLOCK the latest end,
or start."
  (let* ((tasks (plist-get props :tasks))
         (starts (mapcar (lambda (task) (plist-get task :start)) tasks))
         (from (apply #'min starts))
         (ends (delq nil (mapcar (lambda (task) (plist-get task :end)) tasks))))
    ;; The clock only while a task given timestamps runs (no end): finished,
    ;; the axis stretched to now (yesterday's run over 22 hours).
    (if (seq-some (lambda (task) (and (plist-get task :stamped) (null (plist-get task :end)))) tasks)
        (let* ((clock (max from (agent-ui-timeline--now from)))
               (length (agent-ui-timeline--length (- (apply #'max clock ends) from)))
               (unit (and units (/ length (float units)))))
          (list from (+ from length)
                (if unit (+ from (* unit (ffloor (/ (- clock from) unit)))) clock)
                clock))
      ;; The latest start too: a running task starting after the last end
      ;; lay past the axis (outside the SVG).
      (let ((to (apply #'max from (append starts ends))))
        (when (<= to from)
          (setq to (+ from 1)))
        (list from to to to)))))

(defun agent-ui-timeline--end (task span)
  "Where TASK's bar ends: its end, or SPAN's now (`agent-ui-timeline--span')."
  (or (plist-get task :end) (nth 2 span)))

(defun agent-ui-timeline--taken (task span)
  "The time TASK took, shown after its bar: to its end, or SPAN's clock.
To the second, its bar maybe a pixel behind (`agent-ui-timeline--span')."
  (- (or (plist-get task :end) (nth 3 span)) (plist-get task :start)))

(defun agent-ui-timeline--clocked-p (tasks)
  "Whether a time after TASKS' bars is to the clock, changing each second.
One with no end not running: a queued one's wait."
  (seq-some (lambda (task) (not (or (plist-get task :end) (eq (plist-get task :status) 'running)))) tasks))

(defun agent-ui-timeline--text-times (tasks span)
  "The times after TASKS' bars as text, on SPAN: (\"8s\" \"14s ✗\" \"running\").
A failed task's time marked ✗ (its colour alone said it: alike in a
terminal of 8 colours), as a running one says it runs and a queued one's
bar is ░."
  (mapcar (lambda (task)
            (pcase (plist-get task :status)
              ('running "running")
              (status (concat (agent-ui-format-time-taken (agent-ui-timeline--taken task span))
                              (if (eq status 'failed) " ✗" "")))))
          tasks))

(defun agent-ui-timeline--text-widths (tasks times width)
  "The (NAMES . BARS) columns of TASKS as text at WIDTH, TIMES after them.
TIMES: `agent-ui-timeline--text-times' of those shown."
  (let* ((time-width (apply #'max (mapcar #'string-width times)))
         ;; The names' column shrinks first, then the bars, to a column each
         ;; (the bars were 10 at least: lines past narrow widths).  A third
         ;; of the width at most (it was a quarter); a name longer wrapped in
         ;; it (it was cut with …, its rest nowhere).
         (name-width (max 1 (min (apply #'max (mapcar (lambda (task) (string-width (plist-get task :name))) tasks))
                                 (/ width 3)
                                 (- width 3 4 time-width)))))
    ;; 10 columns kept for the times while the bars keep 10 (a time
    ;; changing, the bars don't move), else only what they take.
    (cons name-width (if (>= (- width name-width 14) 10)
                         (- width name-width 14)
                       (max 1 (- width name-width 4 time-width))))))

(defun agent-ui-timeline--gui-widths (tasks ctx)
  "The (NAMES . BARS) widths of TASKS' image for CTX, in pixels.
As in text: the names' column shrinks first, the bars keep a column (they
went to 0 and below: drawn over the names)."
  (let* ((cw (plist-get ctx :char-width))
         (columns (plist-get ctx :width))
         (name-width (* cw (+ 2 (max 1 (min (apply #'max (mapcar (lambda (task) (string-width (plist-get task :name))) tasks))
                                            (/ columns 3)
                                            (- columns 3 10))))))
         (width (* cw columns)))
    (cons name-width (if (>= (- width name-width (* 10 cw)) (* 10 cw))
                         (- width name-width (* 10 cw))
                       (max cw (- width name-width (* 9 cw)))))))

(defun agent-ui-timeline--text (props ctx span)
  "PROPS' timeline as text, for CTX, on SPAN (`agent-ui-timeline--span')."
  (let* ((tasks (plist-get props :tasks))
         (width (plist-get ctx :width)))
    (if (null tasks)
        (propertize "no tasks" 'face 'agent-ui-muted)
      (let* ((from (car span)) (length (- (cadr span) from))
             (shown (seq-take tasks agent-ui-max-rows))
             (times (agent-ui-timeline--text-times shown span))
             (widths (agent-ui-timeline--text-widths tasks times width))
             (name-width (car widths)) (bar-width (cdr widths))
             (cell (lambda (time) (round (* bar-width (/ (- time from) length))))))
        (concat
         (mapconcat
          (lambda (task)
            (let* ((end (agent-ui-timeline--end task span))
                   (a (min (1- bar-width) (funcall cell (plist-get task :start))))
                   (b (max (1+ a) (funcall cell end)))
                   (status (plist-get task :status))
                   (face (cadr (assq status agent-ui-timeline--statuses)))
                   (names (if (<= (string-width (plist-get task :name)) name-width)
                              (list (plist-get task :name))
                            (agent-ui-wrap-lines (plist-get task :name) name-width))))
              (concat (agent-ui-pad (car names) name-width) "  "
                      (make-string a ?\s)
                      (propertize (make-string (- b a) (if (eq status 'queued) ?░ ?█)) 'face face)
                      (make-string (max 0 (- bar-width b)) ?\s) "  "
                      (propertize (nth (cl-position task shown) times)
                                  'face (if (eq status 'failed) 'agent-ui-error 'agent-ui-muted))
                      (mapconcat (lambda (n) (concat "\n" n)) (cdr names) ""))))
          shown "\n")
         "\n"
         ;; The scale: its start, middle and end, within the bars' width; the
         ;; middle only with a space each side, the end only if it fits after
         ;; the start (they ran together: \"0s  13s26s\").
         (propertize
          (let* ((mid (agent-ui-format-time-taken (/ length 2)))
                 (end (agent-ui-format-time-taken length))
                 (zero (agent-ui-timeline--zero end))
                 (mid-at (- (/ bar-width 2) (/ (string-width mid) 2)))
                 (end-at (- bar-width (string-width end)))
                 ;; Its start and a space before the next label (0ms one
                 ;; wider than 0s).
                 (room (1+ (string-width zero)))
                 (scale (cond
                         ((and (>= mid-at room) (>= end-at (+ mid-at (string-width mid) 1)))
                          (concat (agent-ui-pad zero mid-at) (agent-ui-pad mid (- end-at mid-at)) end))
                         ((>= end-at room) (concat (agent-ui-pad zero end-at) end))
                         (t (agent-ui-truncate zero bar-width)))))
            (concat (make-string (+ name-width 2) ?\s) scale))
          'face 'agent-ui-muted))))))

(defun agent-ui-timeline--gui (props ctx span)
  "PROPS' timeline as an image, for CTX, on SPAN (`agent-ui-timeline--span')."
  (let ((tasks (plist-get props :tasks)))
    (if (null tasks)
        (agent-ui-timeline--text props ctx span)
      (let* ((cw (plist-get ctx :char-width)) (lh (plist-get ctx :line-height))
             (from (car span)) (length (- (cadr span) from))
             (widths (agent-ui-timeline--gui-widths tasks ctx))
             (name-width (car widths)) (bar-width (cdr widths))
             (width (* cw (plist-get ctx :width)))
             (bar-left name-width)
             (row (round (* 1.4 lh)))
             (shown (seq-take tasks agent-ui-max-rows))
             ;; Each name wrapped in its column (cut, it was read only in
             ;; part), its row a line taller for each more.
             (names (mapcar (lambda (task)
                              (let ((room (max 1 (- (/ name-width cw) 2))))
                                (if (<= (string-width (plist-get task :name)) room)
                                    (list (plist-get task :name))
                                  (agent-ui-wrap-lines (plist-get task :name) room))))
                            shown))
             (ys (let ((y 0)) (mapcar (lambda (n) (prog1 y (setq y (+ y row (* lh (1- (length n))))))) names)))
             (bottom (if shown (+ (car (last ys)) row (* lh (1- (length (car (last names)))))) 0))
             (svg (svg-create width (+ bottom lh)))
             (fg (agent-ui-chart--color 'default)) (muted (agent-ui-chart--color 'agent-ui-muted))
             (x-of (lambda (time) (+ bar-left (* bar-width (/ (- time from) length))))))
        (cl-loop for task in shown
                 for y in ys
                 for name in names
                 do (let* ((end (agent-ui-timeline--end task span))
                           (status (plist-get task :status))
                           (x0 (funcall x-of (plist-get task :start))) (x1 (max (+ x0 2) (funcall x-of end))))
                      ;; In its column, wrapped (whole on one line, it ran
                      ;; under the bars; cut, it was read only in part).
                      (cl-loop for part in name
                               for i from 0
                               do (agent-ui-chart--svg-text svg ctx part 0 (+ y (* 0.7 row) (* i lh)) :fill fg))
                      (svg-rectangle svg x0 (+ y (* 0.2 row)) (- x1 x0) (* 0.6 row) :rx 2
                                     :fill (agent-ui-chart--color (cadr (assq status agent-ui-timeline--statuses)))
                                     :fill-opacity (if (eq status 'queued) 0.5 1))
                      ;; Its time, where it fits in the image.
                      (let ((time (if (eq status 'running) "running"
                                    (agent-ui-format-time-taken (agent-ui-timeline--taken task span)))))
                        (when (<= (+ x1 (/ cw 2) (* 0.5 lh (string-width time))) width)
                          (agent-ui-chart--svg-text svg ctx time (+ x1 (/ cw 2)) (+ y (* 0.7 row)) :fill muted)))))
        (let* ((y (+ bottom (* 0.8 lh)))
               (end (agent-ui-format-time-taken length))
               (zero (agent-ui-timeline--zero end)))
          (agent-ui-chart--svg-text svg ctx zero bar-left y :fill muted)
          ;; Its end, where it clears its start (they overlapped, narrow).
          (when (>= bar-width (* 0.5 lh (+ 1 (string-width zero) (string-width end))))
            (agent-ui-chart--svg-text svg ctx end (+ bar-left bar-width) y
                                      :fill muted :text-anchor "end")))
        (agent-ui-chart--image svg)))))

(defun agent-ui-timeline--drawn (draw props ctx)
  "PROPS' timeline drawn by DRAW (its text's or image's), for CTX.
On its span (`agent-ui-timeline--span'), its running bars' end the last
of their pixels (or columns) the clock reached.  In an animation's
frames, drawn anew only when that span changes (`agent-ui-memo'): a
running bar grown by a pixel, its axis's end passed (a new image every
0.15 s, then every second, every bar moved)."
  (let ((span (when-let* ((tasks (plist-get props :tasks)))
                (agent-ui-timeline--span
                 props (if (eq draw #'agent-ui-timeline--gui)
                           (cdr (agent-ui-timeline--gui-widths tasks ctx))
                         (cdr (agent-ui-timeline--text-widths
                               tasks
                               (agent-ui-timeline--text-times (seq-take tasks agent-ui-max-rows)
                                                              (agent-ui-timeline--span props))
                               (plist-get ctx :width))))))))
    ;; Its clock only for a time shown to it: drawn anew each second then.
    (agent-ui-memo (list draw props) ctx (lambda () (funcall draw props ctx span))
                   (if (agent-ui-timeline--clocked-p (plist-get props :tasks)) span (butlast span)))))

(agent-ui-define timeline
  "Tasks as bars on a time axis: CI jobs, test shards, a trace's spans.
A task is {\"name\", \"start\", \"end\" or \"duration\", \"status\"}, START
and END seconds or timestamps; a task without END nor DURATION runs until
now (with timestamps, growing).  STATUS running, done, failed or queued
colours it.  Update or append tasks as they go."
  :props ((tasks list "The tasks: {\"name\", \"start\", \"end\", \"duration\", \"status\"}"))
  :example (:title "CI"
            :tasks ((:name "build" :start 0 :duration 8)
                    (:name "test-1" :start 8 :duration 14)
                    (:name "test-2" :start 8 :duration 11 :status "failed")
                    (:name "deploy" :start 22 :duration 4 :status "queued")))
  :animated #'agent-ui-timeline--wait
  :check #'agent-ui-timeline--check
  :text (lambda (props ctx) (agent-ui-timeline--drawn #'agent-ui-timeline--text props ctx))
  :gui (lambda (props ctx) (agent-ui-timeline--drawn #'agent-ui-timeline--gui props ctx)))


(provide 'agent-ui-timeline)

;;; agent-ui-timeline.el ends here
