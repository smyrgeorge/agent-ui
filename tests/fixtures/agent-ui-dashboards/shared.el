;;; shared.el --- a test dashboard: a table filled by two queries, a slow one first -*- lexical-binding: t; -*-
(agent-ui-dashboard
 :ui (:type "table" :id "sites" :title "Sites" :columns ("Site" "State") :key 0
      :rows (("a" "pending") ("b" "pending")))
 :every 0.1
 :fetch (lambda (dashboard)
          (agent-ui-dashboard-run dashboard '("sh" "-c" "sleep 1; echo deployed")
                              (lambda (out) (push 'deploy agent-ui-test-aud-calls)
                                (agent-ui-dashboard-append dashboard "sites" :rows (list (list "a" (string-trim out)))))
                              :component "sites")
          (agent-ui-dashboard-run dashboard '("printf" "up")
                              (lambda (out) (push 'status agent-ui-test-aud-calls)
                                (agent-ui-dashboard-append dashboard "sites" :rows (list (list "b" out))))
                              :component "sites")))
