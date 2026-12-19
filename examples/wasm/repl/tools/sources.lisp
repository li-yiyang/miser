;;; Use host ASDF only to order sources. Miser compiles them into a single
;;; tape; neither ASDF nor a Quicklisp installation is needed in the browser.
(require :asdf)
(asdf:initialize-source-registry
 `(:source-registry (:tree ,(truename "build/deps/")) :ignore-inherited-configuration))
(let ((plan (asdf/plan:make-plan nil 'asdf:load-op "second-climacs-base")))
  (loop for (operation . component) in (asdf/plan:plan-actions plan)
        when (and (typep operation 'asdf:load-op)
                  (typep component 'asdf:cl-source-file))
          do (format t "~S~%" (namestring (asdf:component-pathname component)))))
