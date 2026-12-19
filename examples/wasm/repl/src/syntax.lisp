;;;; Common Lisp support. Incrementalist owns the parse tree and change tracking.
(in-package #:repl-ed)

;; Let Eclector parse #. (disabling its reader macro is a hard error),
;; but never run Incrementalist's test-only evaluator or evaluate user text.
(defmethod eclector.reader:evaluate-expression :around ((client ip::client) expression)
  (declare (ignore expression))
  1)

(defmethod base:buffer ((analyzer ip:analyzer)) (ip:buffer analyzer))

(defmethod base:update-analyzer-from-buffer ((analyzer ip:analyzer) buffer)
  ;; Keep the initial parse bounded on large files. Finish the top-level
  ;; form crossing the viewport; resume from that boundary when scrolling.
  (let ((ip::*last-line* (max (c:line-number (edit:point buffer))
                              (+ (top *window*) (js-oget *terminal* "rows")))))
    (handler-case (ip:update analyzer)
      ;; Recoverable syntax errors are wads. A parser failure must not
      ;; leave ED unable to redraw the buffer or return to the REPL.
      (error (condition)
        (reinitialize-instance (base:view *window*) :analyzer
                               (make-instance 'base:null-analyzer :buffer buffer))
        (setf *hint* (format nil "Analysis disabled: ~A" condition))))))

(defmethod base:update-view-from-analyzer ((view base:view) (analyzer ip:analyzer)))

(defun syntax-cache (&optional force (through (c:line-number (point))))
  ;; Commands can run before redisplay, e.g. after pasting a form.
  (let ((analyzer (base:analyzer (base:view *window*))))
    (when (and force (typep analyzer 'base:null-analyzer))
      (setf analyzer (lisp-analyzer (buffer))))
    (when (typep analyzer 'ip:analyzer)
      (let ((ip::*last-line* through)) (ip:update analyzer))
      (ip:cache analyzer))))

(defun form-source (current-p)
  ;; MAP-WADS-AND-SPACES visits top-level forms from last to first.
  (let ((cache (syntax-cache t)) (row (c:line-number (point)))
        (col (c:cursor-position (point))))
    (ip:map-wads-and-spaces
     cache 0 row
     (lambda (wad)
       (let* ((start (ip:absolute-start-line wad)) (end (+ start (ip:height wad))))
         (when (and (typep wad 'ip:cst-wad)
                    (if current-p
                        (and (or (< start row) (<= (ip:start-column wad) col))
                             (or (> end row) (>= (ip:end-column wad) col)))
                        (or (< end row) (and (= end row) (<= (ip:end-column wad) col)))))
           (return-from form-source
             (with-output-to-string (out)
               (loop for i from start to end
                     do (unless (= i start) (terpri out))
                        (write-string (ip:line-contents cache i) out
                                      :start (if (= i start) (ip:start-column wad) 0)
                                      :end (when (= i end) (ip:end-column wad)))))))))
     (constantly nil))
    (error "No top-level form at point")))

(defun token-symbol (token)
  (when (typep token 'ip:existing-symbol-token)
    (let ((pkg (find-package (ip:package-name token))))
      (when pkg (find-symbol (ip:name token) pkg)))))

(defun indentation (cache row closing-p shifts)
  ;; The innermost enclosing list determines the margin. Never reindent
  ;; the contents of a multiline string or block comment.
  (loop for (line . wad) in (ip:find-wads-containing-position cache row 0 :end-relation '<=)
        when (< line row) do
          (cond ((or (typep wad 'ip:block-comment-wad)
                     (and (typep wad 'ip:atom-wad) (stringp (cst:raw wad))))
                 (return nil))
                ((typep wad 'ip:cons-wad)
                 (let* ((text (ip:line-contents cache line))
                        (head (first (ip:children wad))) (arg (second (ip:children wad)))
                        (op (token-symbol (car (cst:raw wad))))
                        (open (display-text text nil 0 most-positive-fixnum (ip:start-column wad)))
                        (base (+ open (gethash line shifts 0))))
                   (return
                     (cond (closing-p base)
                           ((typep head 'ip:cons-wad) (1+ base))
                           ((and arg (= line (ip:absolute-start-line arg))
                                 (typep arg 'ip:cst-wad)
                                 (or (eq op 'if) (not (or (macro-function op) (special-operator-p op)))))
                            (+ (gethash line shifts 0)
                               (display-text text nil 0 most-positive-fixnum (ip:start-column arg))))
                           (t (+ base +tab-width+)))))))
        finally (return 0)))

(defun indent-for-tab-command ()
  (multiple-value-bind (begin end) (region)
    (let* ((first (c:line-number (or begin (point))))
           (last (if end (- (c:line-number end) (if (c:beginning-of-line-p end) 1 0)) first))
           (cache (syntax-cache nil last)) (shifts (make-hash-table)))
      (if (and (not cache) (not begin))
          (let ((col (display-text (line-text (buffer) first) nil 0 most-positive-fixnum
                                   (c:cursor-position (point)))))
            (loop repeat (cell-width #\Tab col) do (perform 'edit:insert-item #\Space)))
          ;; Use one parse snapshot. Account for earlier lines shifted by this
          ;; command; Cluffer keeps point and mark attached during edits.
          (edit:with-temporary-cursor (cursor (buffer))
            (loop for row from first to last
                  for text = (line-text (buffer) row)
                  for n = (or (position-if-not (lambda (ch) (find ch '(#\Space #\Tab))) text)
                              (length text))
                  for old = (display-text text nil 0 most-positive-fixnum n)
                  for indent = (cond ((and begin (= n (length text))) nil)
                                     ((not cache) (+ old +tab-width+))
                                     (t (indentation cache row (and (< n (length text))
                                                                    (char= (char text n) #\))) shifts)))
                  when indent do
                    (unless (= old indent)
                      (edit:move-cursor-to-line cursor row 0)
                      (loop repeat n do (edit:delete-item-forward cursor))
                      (edit:insert-items cursor (make-string indent :initial-element #\Space))
                      (setf (gethash row shifts) (- indent old) (edit:data 'modified (site)) t))
                    (when (and (not begin) (< (c:cursor-position (point)) n) (= old indent))
                      (setf (c:cursor-position (point)) n)))))
      (setf (edit:preferred-column (site)) (c:cursor-position (point))))))

(defun signature (symbol)
  (when (and symbol (fboundp symbol))
    (multiple-value-bind (args known) (miser-ext:function-lambda-list symbol)
      (when known
        (let ((*print-pretty* nil) (*print-length* 20) (*print-level* 5))
          (format nil "~(~A~)" (cons symbol args)))))))

(defun context-symbol (cache kind)
  ;; Incrementalist returns the innermost expression first. For the live
  ;; signature use the enclosing call, not a function named by an argument.
  (when cache
    (loop for (start . wad) in (ip:find-wads-containing-position
                                 cache (c:line-number (point)) (c:cursor-position (point))
                                 :end-relation '<=)
          when (typep wad 'ip:comment-wad) return nil
          thereis (let ((symbol (token-symbol
                                 (typecase wad
                                   (ip:atom-wad (unless (eq kind :call) (cst:raw wad)))
                                   (ip:cons-wad (car (cst:raw wad)))))))
                    (when (and symbol (if (eq kind 'variable) (boundp symbol) (fboundp symbol)))
                      symbol)))))

(defun syntax-hint (analyzer)
  (when (typep analyzer 'ip:analyzer)
    (signature (context-symbol (ip:cache analyzer) :call))))

(defun wad-style (wad)
  (typecase wad
    (ip:comment-wad "[0;32m")
    (ip:ignored-wad "[0;2m")
    (ip:word-wad (when (ip:misspelled wad) "[0;4;33m"))
    (ip:atom-wad
     (let ((value (cst:raw wad)))
       (typecase value
         (number "[0;36m") (string "[0;33m")
         (ip:symbol-token
          (cond ((equal (ip:package-name value) "KEYWORD") "[0;35m")
                ((equal (ip:package-name value) "COMMON-LISP")
                 (let ((symbol (find-symbol (ip:name value) :cl)))
                   (if (or (special-operator-p symbol) (macro-function symbol))
                       "[0;1;94m" "[0;94m"))))))))))

(defun visible-styles (analyzer top limit)
  ;; Source columns are character indices. DISPLAY-TEXT handles terminal cells.
  (unless (typep analyzer 'ip:analyzer) (return-from visible-styles nil))
  (let ((cache (ip:cache analyzer)) (rows (make-array (- limit top) :initial-element nil))
        (row (c:line-number (point))) (col (c:cursor-position (point))))
    (labels ((paint (line start end style)
               (when (<= top line (1- limit))
                 (let* ((i (- line top)) (n (ip:line-length cache line))
                        (colors (or (aref rows i)
                                    (setf (aref rows i) (make-array n :initial-element nil)))))
                   (fill colors style :start (min start n) :end (min (or end n) n)))))
             (visit (wad)
               (let* ((first (ip:absolute-start-line wad)) (last (+ first (ip:height wad)))
                      (start (ip:start-column wad)) (end (ip:end-column wad)))
                 (when (and (< first limit) (>= last top))
                   (let ((style (wad-style wad)))
                     (when style
                       (loop for i from (max top first) to (min last (1- limit))
                             do (paint i (if (= i first) start 0) (when (= i last) end) style))))
                   (unless (typep wad 'ip:text-wad)
                     ;; Check prose, not arbitrary Lisp identifiers.
                     (unless (or (typep wad 'ip:ignored-wad)
                                 (and (typep wad 'ip:atom-wad) (typep (cst:raw wad) 'ip:symbol-token)))
                       (mapc #'visit (ip:children wad)))
                     (when (and (typep wad 'ip:cst-wad) (plusp end)
                                (or (and (= row first) (= col start))
                                    (and (= row last) (= col end)))
                                (null (ip:errors wad))
                                (eql #\( (char (ip:line-contents cache first) start))
                                (eql #\) (char (ip:line-contents cache last) (1- end))))
                       (paint first start (1+ start) "[0;7m")
                       (paint last (1- end) end "[0;7m"))
                     (dolist (err (ip:errors wad))
                       (if (typep (ip:condition err) 'eclector.reader:missing-delimiter)
                           (paint first start (1+ start) "[0;4;31m")
                           (paint (ip:absolute-start-line err) (ip:start-column err)
                                  (max (1+ (ip:start-column err)) (ip:end-column err)) "[0;4;31m"))))))))
      (ip:map-wads-and-spaces cache top (1- limit) #'visit (constantly nil)))
    rows))
