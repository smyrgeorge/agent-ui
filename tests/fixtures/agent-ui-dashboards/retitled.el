;;; retitled.el --- a test dashboard whose query's callback sets its component's title -*- lexical-binding: t; -*-
(agent-ui-dashboard
 :ui (:type "table" :id "t" :title "Static" :columns ("A"))
 :fetch (lambda (dashboard)
          (agent-ui-dashboard-run dashboard '("sh" "-c" "if test -f slow; then sleep 2.5; fi; cat out.json 2>/dev/null || echo '{\"title\": \"Updated at run end\"}'")
                              (lambda (out) (push 'done agent-ui-test-aud-calls)
                                (agent-ui-dashboard-update dashboard "t" :rows '(("x")))
                                (when-let* ((title (alist-get 'title out)))
                                  (agent-ui-dashboard-update dashboard "t" :title title)))
                              :component "t")))
