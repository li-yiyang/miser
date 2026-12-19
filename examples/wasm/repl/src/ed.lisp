;;;; A single Xterm window for Second Climacs. Loaded only by CL:ED.
(defpackage #:repl-ed
  (:use #:cl)
  (:local-nicknames (#:base #:second-climacs-base) (#:edit #:text.editing)
                    (#:c #:cluffer) (#:term #:miser-term))
  (:import-from #:repl #:*terminal* #:*escape* #:js-oget #:emit))
(in-package #:repl-ed)

(defclass terminal-window ()
  ((view :initform nil :accessor base:view)
   (top :initform 0 :accessor top)
   (left :initform 0 :accessor left)))

(defvar *application* (make-instance 'base:application))
(defvar *window* (make-instance 'terminal-window))
(defvar *prefix* nil)
(defvar *prompt* nil)
(defvar *answer* "")
(defvar *message* "")

(defun site () (base:site (base:view *window*)))
(defun point () (edit:point (site)))
(defun buffer () (c:buffer (point)))
(defun name (view) (edit:data 'name (base:site view)))

(defun read-lines (point stream)
  ;; A new standard buffer has a single empty closed line. Populate each
  ;; fresh line in bulk: per-character CLOS dispatch dominates Wasm load time.
  ;; Split at the end so the right-sticky point follows the new empty line.
  (loop for line = (c:line point)
        do (multiple-value-bind (text eof) (read-line stream nil "")
             (when (plusp (length text))
               (reinitialize-instance line :contents (coerce text 'simple-vector))
               (cluffer-internal:notify-item-count-changed
                (cluffer-internal:dock line) (length text)))
             (when eof (return))
             (setf (c:cursor-position point) (length text))
             (c:split-line point)))
  (edit:move-cursor-to-line point 0))

(defun make-view (name &optional input)
  (let* ((buffer (base:make-empty-standard-buffer))
         (analyzer (make-instance 'base:null-analyzer :buffer buffer))
         (view (make-instance 'base:view :analyzer analyzer)))
    (setf (edit:data 'name (base:site view)) name)
    (when input (read-lines (edit:point buffer) input))
    view))

(defparameter *scratch-tip*
  (format nil ";; C-c C-c: evaluate in REPL   C-x C-c: return without evaluating~%"))

(defun scratch-view ()
  (or (find "*Scratch*" (base:views *application*) :key #'name :test #'equal)
      (let ((view (make-view "*Scratch*")))
        (setf (edit:data 'reset-scratch (base:site view)) t)
        view)))

(defun reset-scratch (site)
  ;; Keep the same Cluffer buffer and point. Clearing scratch isn't a kill.
  (let ((point (edit:point site)))
    (unless (and (c:beginning-of-buffer-p point) (c:end-of-buffer-p point))
      (edit:delete point edit:buffer :forward))
    (edit:insert-items point *scratch-tip*)
    (edit:deactivate-mark site)
    (setf (edit:preferred-column site) 0
          (edit:data 'reset-scratch site) nil
          (edit:data 'definitions site) nil
          (edit:data 'modified site) nil)))

(defun select-view (view)
  (when (edit:data 'reset-scratch (base:site view))
    (reset-scratch (base:site view)))
  (when (base:view *window*) (base:hide-view (base:view *window*)))
  (setf (base:view *window*) view
        (base:views *application*) (cons view (remove view (base:views *application*)))
        (top *window*) 0 (left *window*) 0)
  (base:expose-view view *window*))

(defun switch-buffer (name)
  (let ((views (base:views *application*)))
    (select-view (or (if (zerop (length name)) (second views)
                         (find name views :key #'name :test #'string=))
                     (error "No such buffer: ~A" name)))))

;;;; Files and definitions

(defun file-path (file)
  (let ((path (merge-pathnames (translate-logical-pathname (pathname file)) #p"/opfs/")))
    (unless (pathname-name path) (error "Expected a file name"))
    path))

(defun file-view (path)
  (find path (base:views *application*) :test #'equal
        :key (lambda (v) (edit:data 'path (base:site v)))))

(defun visit (file &optional position)
  (let* ((path (file-path file))
         (view (or (file-view path)
                   (with-open-file (in path :if-does-not-exist (if position :error nil))
                     (let ((v (make-view (namestring path) in)))
                       (setf (edit:data 'path (base:site v)) path)
                       v)))))
    ;; Miser records byte offsets. Count complete lines, then decode only the
    ;; partial line before point. Never reload a modified visiting buffer.
    (when (and position (not (edit:data 'modified (base:site view))))
      (with-open-file (in path :element-type '(unsigned-byte 8))
        (let* ((bytes (make-array (min position (file-length in)) :element-type '(unsigned-byte 8)))
               (end (read-sequence bytes in))
               (start (1+ (or (position 10 bytes :end end :from-end t) -1))))
          (let* ((site (base:site view))
                 (row (count 10 bytes :end end))
                 (col (length (miser-ext:octets-to-string bytes :start start :end end))))
            (edit:move-cursor-to-line (edit:point site) row col)
            (setf (edit:preferred-column site) col)))))
    view))

(defun line-text (buffer number)
  (coerce (c:items (c:find-line buffer number)) 'string))

(defun write-buffer (stream)
  (let ((buffer (buffer)))
    (dotimes (i (c:line-count buffer))
      (unless (zerop i) (terpri stream))
      (write-string (line-text buffer i) stream))))

(defun save (file)
  (let* ((path (file-path file)) (other (file-view path)))
    (when (and other (not (eq other (base:view *window*))))
      (error "Already visiting ~A" path))
    (when (equal (second (pathname-directory path)) "miser")
      (error "Read-only asset; use C-x C-w to save a copy"))
    (ensure-directories-exist path)
    (with-open-file (out path :direction :output :if-exists :supersede)
      (write-buffer out))
    (setf (edit:data 'modified (site)) nil
          (edit:data 'path (site)) path
          (edit:data 'name (site)) (namestring path)
          *message* (format nil "Wrote ~A" path))))

(defun definition (symbol)
  (check-type symbol symbol)
  (dolist (kind '(nil :class :structure :condition :variable :constant :type
                  :symbol-macro :compiler-macro :setf-expander))
    (multiple-value-bind (file offset) (miser-ext:definition-source symbol kind)
      (when file
        (let ((path (miser-ext:resolve-source-pathname file)))
          ;; The web host has a flat, lazily fetched runtime source tree.
          (when (or (eql 0 (search "src/" file)) (eql 0 (search "examples/" file)))
            (setf path (merge-pathnames (substitute #\- #\/ file) #p"/miser/")))
          (return-from definition (visit path (or offset 0)))))))
  (let* ((source (gethash symbol repl::*definitions*))
         (view (find-if (lambda (v) (member symbol (edit:data 'definitions (base:site v))))
                        (base:views *application*))))
    (cond (view view)
          (source
           (let ((v (make-view (prin1-to-string symbol) (make-string-input-stream source))))
             (setf (edit:data 'definitions (base:site v)) (list symbol))
             v))
          (t (error "No source for ~S" symbol)))))

;;;; Redisplay. Only the visible lines are rendered, in one terminal write.

(defun cell-width (ch col)
  (cond ((char= ch #\Tab) (- 8 (mod col 8)))
        ((or (< (char-code ch) 32) (<= 127 (char-code ch) 159)) 1)
        (t (term:char-display-width ch))))

(defun display-text (text out left width &optional (end (length text)))
  ;; Never pass control sequences in a file or diagnostic through to Xterm.
  (loop with col = 0 for i below end for ch = (char text i)
        for size = (cell-width ch col) for next = (+ col size)
        while (< col (+ left width))
        do (when (and out (>= next left))
             (cond ((or (char= ch #\Tab) (< col left) (> next (+ left width)))
                    (loop repeat (- (min next (+ left width)) (max col left))
                          do (write-char #\Space out)))
                   ((or (< (char-code ch) 32) (<= 127 (char-code ch) 159))
                    (write-char #\? out))
                   (t (write-char ch out))))
           (setq col next)
        finally (return col)))

(defmethod base:update-view-from-analyzer ((view base:view) (buffer base:standard-buffer))
  ;; The null analyzer has no display cache to update.
  nil)

(defmethod base:update-window-from-view ((window terminal-window) (view base:view))
  (let* ((rows (max 3 (js-oget *terminal* "rows")))
         (cols (max 1 (js-oget *terminal* "cols")))
         (height (- rows 2)) (buffer (buffer)) (point (point))
         (lines (c:line-count buffer)) (line (c:line-number point))
         (col (display-text (line-text buffer line) nil 0 most-positive-fixnum
                            (c:cursor-position point)))
         (echo (if *prompt* (concatenate 'string *message* *answer*) *message*)))
    (setf (top window) (min line (max (top window) (- (1+ line) height)))
          (left window) (min col (max (left window) (- (1+ col) cols))))
    (emit
     (with-output-to-string (out)
       (flet ((csi (s) (write-string *escape* out) (write-string s out)))
         (csi "[?25l") (csi "[H")
         (loop for i from (top window) below (+ (top window) height)
               do (csi "[K")
                  (when (< i lines)
                    (display-text (line-text buffer i) out (left window) cols))
                  (write-char #\Return out) (terpri out))
         (csi "[K") (csi "[7m")
         (display-text (format nil " ~A ~A   L~D C~D   C-x C-c: REPL "
                               (if (edit:data 'modified (site)) "**" "--")
                               (name view) (1+ line) col) out 0 cols)
         (csi "[0m") (write-char #\Return out) (terpri out)
         (csi "[K") (display-text echo out 0 cols)
         (unless *prompt*
           (format out "~A[~D;~DH" *escape* (1+ (- line (top window)))
                   (1+ (- col (left window)))))
         (csi "[?25h"))))))

;;;; Commands. The Cluffer buffer's primary editing site owns point, mark,
;;;; preferred column, insertion stack and search state.

(defun perform (operation &rest arguments)
  (apply #'edit:perform (buffer) operation arguments)
  (when (member operation '(edit:insert-item edit:delete edit:yank))
    (setf (edit:data 'modified (site)) t)))

(defun move (unit direction) (perform 'edit:move unit direction))

(defun ask (message function)
  (setf *message* message *prompt* function *answer* ""))

(defun answer (ch)
  (case (char-code ch)
    ((10 13) (let ((fn *prompt*))
               (setf *prompt* nil *message* "")
               (funcall fn *answer*)))
    ((8 127) (when (plusp (length *answer*))
               (setf *answer* (subseq *answer* 0 (1- (length *answer*))))))
    (otherwise (when (graphic-char-p ch)
                 (setf *answer* (concatenate 'string *answer* (string ch)))))))

(defun evaluate-form (current-p)
  ;; Read, but never evaluate, preceding forms. C-x C-e must not accidentally
  ;; run the entire file, including forms after point.
  (let* ((*package* repl::*current-package*)
         (*standard-output* (make-string-output-stream))
         (*error-output* *standard-output*)
         (text (with-output-to-string (out) (write-buffer out)))
         (offset (+ (c:cursor-position (point))
                    (loop for i below (c:line-number (point))
                          sum (1+ (c:item-count (c:find-line (buffer) i))))))
         (eof (list nil)) (form eof))
    (with-input-from-string (in text :end (unless current-p offset))
      (let ((*read-eval* nil))
        (loop for next = (read-preserving-whitespace in nil eof)
              until (eq next eof) do (setf form next)
              until (>= (file-position in) offset))))
    (when (eq form eof) (error "No top-level form at point"))
    (let ((value (eval form)) (name (repl::defining-name form)))
      (when name
        (pushnew name (edit:data 'definitions (site))))
      (setf *message* (format nil "~A=> ~S" (get-output-stream-string *standard-output*) value)))))

(defun leave-editor ()
  (base:hide-view (base:view *window*))
  (setf (base:view *window*) nil repl::*editor* nil)
  (emit (concatenate 'string *escape* "[?1049l")))

(defun quit ()
  (leave-editor)
  (repl::draw-line))

(defun evaluate-buffer-in-repl ()
  (let* ((view (base:view *window*))
         (scratch (equal (name view) "*Scratch*"))
         (text (with-output-to-string (out) (write-buffer out))))
    (leave-editor)
    ;; Do not include the editor's hint in recorded definition sources.
    (when (and scratch (eql 0 (search *scratch-tip* text)))
      (setf text (subseq text (length *scratch-tip*))))
    (when (and (repl::evaluate-line text) scratch)
      (setf (edit:data 'reset-scratch (base:site view)) t))
    (unless repl::*editor* (repl::draw-line))))

(defun kill-current-buffer ()
  (flet ((kill (answer)
           (when (string-equal answer "yes")
             (pop (base:views *application*))
             (let ((next (first (base:views *application*))))
               (if next (select-view next) (quit))))))
    (if (edit:data 'modified (site)) (ask "Discard changes? Type yes: " #'kill)
        (kill "yes"))))

(defun list-buffers ()
  (setf *message* (format nil "~{~A~^  ~}" (mapcar #'name (base:views *application*)))))

(defun switch-to-buffer ()
  (let ((previous (second (base:views *application*))))
    (ask (format nil "Buffer (~A): " (if previous (name previous) "")) #'switch-buffer)))

(defun find-file () (ask "Find file: " (lambda (s) (select-view (visit s)))))
(defun write-file () (ask "Write file: " #'save))
(defun save-buffer ()
  (let ((path (edit:data 'path (site))))
    (if path (save path) (write-file))))

(defun control-x (ch)
  (case (char-code ch)
    (2 (list-buffers))
    (3 (quit))
    (5 (evaluate-form nil))
    (6 (find-file))
    (19 (save-buffer))
    (23 (write-file))
    (otherwise
     (case (char-downcase ch)
       (#\b (switch-to-buffer))
       (#\k (kill-current-buffer))
       (otherwise (setf *message* "Undefined C-x key"))))))

(defun execute-command (name)
  (let ((command (find name '(list-buffers switch-to-buffer kill-current-buffer
                              find-file save-buffer write-file evaluate-buffer-in-repl quit)
                       :test #'string-equal)))
    (unless command (error "Unknown command: ~A" name))
    (funcall command)))

(defun key (ch)
  (case (char-code ch)
    (0 (perform 'edit:set-mark) (setf *message* "Mark set"))
    (1 (move edit:line-boundary :backward))
    (2 (move edit:item :backward))
    (3 (setf *prefix* :c *message* "C-c"))
    (4 (perform 'edit:delete edit:item :forward))
    (5 (move edit:line-boundary :forward))
    (6 (move edit:item :forward))
    ((8 127) (perform 'edit:delete edit:item :backward))
    ((10 13) (perform 'edit:insert-item #\Newline))
    (11 (perform 'edit:delete edit:semi-line :forward))
    (12 (setf (top *window*) (max 0 (- (c:line-number (point))
                                         (floor (js-oget *terminal* "rows") 2)))))
    (14 (move edit:line :forward))
    (16 (move edit:line :backward))
    (19 (ask "Search: " (lambda (s) (perform 'text.editing.search:search s :forward))))
    (23 (perform 'edit:delete edit:region :forward))
    (24 (setf *prefix* :x *message* "C-x"))
    (25 (perform 'edit:yank :forward))
    (otherwise (when (or (graphic-char-p ch) (char= ch #\Tab))
                 (perform 'edit:insert-item ch)))))

(defun dispatch (event &optional ch parameter)
  (unless (or *prompt* (eq event :draw)) (setf *message* ""))
  (cond ((eq event :draw) (base:update-window *application* *window*))
        ((eq event :error)
         (setf *prefix* nil *prompt* nil *message* (princ-to-string ch))
         (base:update-window *application* *window*))
        ((eql ch (code-char 7))
         (setf *prefix* nil *prompt* nil *message* "Quit")
         (edit:deactivate-mark (site)))
        (*prompt* (when (eq event :key) (answer ch)))
        (*prefix*
         (case (prog1 *prefix* (setf *prefix* nil))
           (:x (control-x ch))
           (:c (if (= (char-code ch) 3) (evaluate-buffer-in-repl)
                   (setf *message* "Undefined C-c key")))))
        ((eq event :csi)
         (case ch
           (#\A (move edit:line :backward)) (#\B (move edit:line :forward))
           (#\C (move edit:item :forward)) (#\D (move edit:item :backward))
           (#\H (move edit:line-boundary :backward)) (#\F (move edit:line-boundary :forward))
           (#\~ (when (eql parameter 3) (key (code-char 4))))))
        ((eq event :meta)
         (case ch
           (#\f (move edit:word :forward)) (#\b (move edit:word :backward))
           (#\< (move edit:buffer-boundary :backward)) (#\> (move edit:buffer-boundary :forward))
           (#\w (perform 'edit:copy edit:region :forward))
           (#\x (ask "M-x " #'execute-command))
           (#\. (ask "Definition: "
                     (lambda (s)
                       (let ((*package* repl::*current-package*) (*read-eval* nil))
                         (select-view (definition (read-from-string s)))))))
           (otherwise (when (= (char-code ch) 24) (evaluate-form t)))))
        (t (key ch)))
  nil)

(defun start (&optional (target nil supplied-p))
  (select-view (cond ((not supplied-p) (scratch-view))
                     ((symbolp target) (definition target))
                     (t (visit target))))
  (unless repl::*editor* (emit (concatenate 'string *escape* "[?1049h")))
  (setf *prefix* nil *prompt* nil *message* "" repl::*editor* #'dispatch))

(setf repl::*ed-entry* #'start)
