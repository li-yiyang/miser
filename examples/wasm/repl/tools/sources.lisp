;;; Host ASDF orders sources; only compiled Miser tapes go to the browser.
(require :asdf)
(asdf:initialize-source-registry
 `(:source-registry (:tree ,(truename "build/deps/")) :ignore-inherited-configuration))

(defun sources (system)
  (loop for (op . file) in (asdf/plan:plan-actions
                            (asdf/plan:make-plan nil 'asdf:load-op system))
        when (and (typep op 'asdf:load-op) (typep file 'asdf:cl-source-file))
          collect (namestring (asdf:component-pathname file))))

;; Spell's SIMPLE lookup only needs membership. Store all spellings in
;; sorted, fixed-width groups instead of dumping a trie of CLOS instances.
(let ((groups (make-hash-table)) (*read-eval* nil))
  (with-open-file (in (asdf:system-relative-pathname "spell" "english.txt"))
    (loop for line = (read-line in nil) while line
          when (char= (char line 0) #\")
            do (let ((word (read-from-string line)))
                 ;; Keep ASCII groups byte-addressable on UTF-8 Miser.
                 (push word (gethash (if (every (lambda (c) (< (char-code c) 128)) word)
                                         (length word) 0) groups)))))
  (with-open-file (out "build/words.lisp" :direction :output :if-exists :supersede)
    (format out "(in-package :spell)~%(defparameter *english-dictionary* #(~%")
    (loop for n from 0 to (loop for k being the hash-keys of groups maximize k)
          do (print (if (zerop n) (gethash n groups)
                        (with-output-to-string (s)
                          (dolist (word (sort (gethash n groups) #'string<))
                            (write-string word s)))) out))
    (format out ") ~S)~%" (uiop:read-file-string
                          (asdf:system-relative-pathname "spell" "english.LICENSE")))))

(let ((core (remove-duplicates (append (sources "second-climacs-base")
                                       (sources "second-climacs-command"))
                               :test #'equal :from-end t)))
  (format t "~{~S~%~}" core)
  (with-open-file (out "build/lisp-sources" :direction :output :if-exists :supersede)
    (dolist (path (sources "incrementalist"))
      (unless (member path core :test #'equal)
        (when (equal path (namestring (asdf:system-relative-pathname "spell" "english.lisp")))
          (format out "~S~%~S~%" (namestring (truename "build/words.lisp"))
                  (namestring (truename "tools/spell.lisp"))))
        (format out "~S~%" path)))))
