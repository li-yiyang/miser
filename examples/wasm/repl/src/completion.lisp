;;;; Completion at point and in the echo area. Never READ or intern a prefix.
(in-package #:repl-ed)

(defun completion (prefix names)
  ;; The first and last matches bound the common prefix of the whole set.
  (let* ((n (length prefix))
         (matches (sort (remove-if-not (lambda (s) (and (>= (length s) n)
                                                         (string-equal s prefix :end1 n)))
                                       names) #'string-lessp))
         (first (car matches)) (last (car (last matches)))
         (end (and first (or (mismatch first last :test #'char-equal) (length first)))))
    (cond ((null first) (setf *hint* "No match"))
          ((cdr matches)
           (setf *hint* (format nil "~D matches" (length matches))
                 *choices* (format nil " ~{~A~^  ~} " (subseq matches 0 (min 12 (length matches)))))))
    (when first (subseq first 0 end))))

(defun symbol-parts (text package)
  (let* ((colon (position #\: text :from-end t))
         (start (if colon (1+ colon) 0)) (prefix (subseq text start))
         (internal (and colon (plusp colon) (eql #\: (char text (1- colon)))))
         (pkg (find-package (cond ((null colon) package) ((zerop colon) :keyword)
                                  (t (string-upcase (subseq text 0 (if internal (1- colon) colon))))))))
    (values prefix pkg (and colon (not internal)))))

(defun symbol-suffix (text package)
  (multiple-value-bind (prefix pkg external) (symbol-parts text package)
    (let (names)
      (when pkg
        (if external
            (do-external-symbols (s pkg) (push (symbol-name s) names))
            (do-symbols (s pkg) (push (symbol-name s) names))))
      (let ((match (completion prefix names)))
        (when match
          (let ((suffix (subseq match (length prefix))))
            (if (some #'upper-case-p prefix) suffix (string-downcase suffix))))))))

(defun lookup-symbol (name)
  (multiple-value-bind (text pkg external) (symbol-parts name repl::*current-package*)
    (when pkg
      (multiple-value-bind (symbol status) (find-symbol (string-upcase text) pkg)
        (when (or (not external) (eq status :external)) symbol)))))

(defun complete-symbol ()
  (let* ((cache (syntax-cache)) (point (point))
         (line (c:line-number point)) (col (c:cursor-position point)))
    (when (and cache (plusp col))
      (dolist (entry (ip:find-wads-containing-position cache line (1- col)))
        (let ((wad (cdr entry)))
          (when (and (typep wad 'ip:atom-wad) (typep (cst:raw wad) 'ip:interned-symbol-token)
                     (= (car entry) line) (zerop (ip:height wad)) (= (ip:end-column wad) col))
            (let ((text (subseq (ip:line-contents cache line) (ip:start-column wad) col)))
              (unless (find-if (lambda (ch) (find ch "|\\")) text)
                (let ((suffix (symbol-suffix text (or (ip:state-value wad '*package*)
                                                     repl::*current-package*))))
                  (when suffix (loop for ch across suffix do (perform 'edit:insert-item ch)))
                  (return-from complete-symbol))))))))
    (setf *hint* "No symbol at point")))

(defun complete-file (text)
  (let* ((start (1+ (or (position #\/ text :from-end t) -1)))
         (dir (file-path (subseq text 0 start)))
         ;; Avoid statting (and downloading) unrelated runtime sources.
         (pattern (if (equal (second (pathname-directory dir)) "miser")
                      (concatenate 'string (subseq text start) (if (position #\. text :start start) "*" "*.*"))
                      "*.*")))
    (completion text (loop for file in (directory (merge-pathnames pattern dir))
                           collect (concatenate 'string (subseq text 0 start)
                                                (enough-namestring file dir))))))

(defun complete-answer ()
  (setf *answer*
        (or (case *completion*
              (:command (completion *answer* (mapcar #'string-downcase *commands*)))
              (:buffer (completion *answer* (mapcar #'name (base:views *application*))))
              (:symbol (concatenate 'string *answer* (symbol-suffix *answer* repl::*current-package*)))
              (:file (complete-file *answer*)))
            *answer*)))
