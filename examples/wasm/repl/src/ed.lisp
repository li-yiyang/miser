;;;; A single Xterm window for Second Climacs. Loaded only by CL:ED.
(defpackage #:repl-ed
  (:use #:cl)
  (:local-nicknames (#:base #:second-climacs-base) (#:edit #:text.editing)
                    (#:c #:cluffer) (#:term #:miser-term) (#:ip #:incrementalist))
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
(defvar *hint* nil)
(defvar *choices* nil)
(defvar *help* nil)
(defvar *completion* nil)
(defparameter *commands* '(list-buffers switch-to-buffer kill-current-buffer complete-symbol indent-for-tab-command
                           find-file save-buffer write-file evaluate-buffer-in-repl quit))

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

(defun lisp-analyzer (buffer)
  (make-instance 'ip:analyzer :buffer buffer :initial-reader-state
                 (ip:make-initial-reader-state :package (package-name repl::*current-package*))))

(defun make-view (name &optional input (lisp t))
  (let* ((buffer (base:make-empty-standard-buffer))
         (analyzer (if lisp (lisp-analyzer buffer)
                       (make-instance 'base:null-analyzer :buffer buffer)))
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

(defun file-path (file &optional write-p)
  ;; Honor repository-relative paths, but prefer existing user files.
  ;; Newly created files and Write As still default to OPFS.
  (let* ((path (translate-logical-pathname (pathname file)))
         (dir (pathname-directory path)) (local (merge-pathnames path #p"/opfs/")))
    (if (and (not write-p) (eq (first dir) :relative)
             (member (second dir) '("src" "examples") :test #'equal)
             (not (probe-file local)))
        (or (probe-file (merge-pathnames path #p"/miser/")) local)
        local)))

(defun file-view (path)
  (find path (base:views *application*) :test #'equal
        :key (lambda (v) (edit:data 'path (base:site v)))))

(defun visit (file &optional position)
  (unless (pathname-name (pathname file)) (error "Expected a file name"))
  (let* ((path (file-path file))
         (view (or (file-view path)
                   (with-open-file (in path :if-does-not-exist (if position :error nil))
                     (let* ((lisp (member (pathname-type path) '("lisp" "lsp" "cl" "asd")
                                          :test #'string-equal))
                            (v (make-view (namestring path) in lisp)))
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
  (let* ((path (file-path file t)) (other (file-view path)))
    (unless (pathname-name path) (error "Expected a file name"))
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
          (when (or (eql 0 (search "src/" file)) (eql 0 (search "examples/" file)))
            (setf path (merge-pathnames path #p"/miser/")))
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

(defconstant +tab-width+ 2)

(defun cell-width (ch col)
  (cond ((char= ch #\Tab) (- +tab-width+ (mod col +tab-width+)))
        ((or (< (char-code ch) 32) (<= 127 (char-code ch) 159)) 1)
        (t (term:char-display-width ch))))

(defun display-text (text out left width &optional (end (length text)) styles)
  ;; Never pass control sequences in a file or diagnostic through to Xterm.
  (loop with col = 0 with style = nil for i below end for ch = (char text i)
        for size = (cell-width ch col) for next = (+ col size)
        while (< col (+ left width))
        do (when (and out (>= next left))
             (when (and styles (not (eq style (aref styles i))))
               (setq style (aref styles i))
               (write-string *escape* out) (write-string (or style "[0m") out))
             (cond ((or (char= ch #\Tab) (< col left) (> next (+ left width)))
                    (loop repeat (- (min next (+ left width)) (max col left))
                          do (write-char #\Space out)))
                   ((or (< (char-code ch) 32) (<= 127 (char-code ch) 159))
                    (write-char #\? out))
                   (t (write-char ch out))))
           (setq col next)
        finally (when style (write-string *escape* out) (write-string "[0m" out))
                (return col)))

(defun region ()
  (when (edit:mark-active-p (site))
    (let ((point (point)) (mark (edit:mark (site))))
      (cond ((c:cursor< point mark) (values point mark))
            ((c:cursor< mark point) (values mark point))))))

(defun selection ()
  (multiple-value-bind (start end) (region)
    (when start
      (list (c:line-number start) (c:cursor-position start)
            (c:line-number end) (c:cursor-position end)))))

(defun display-line (out text row left width styles selection)
  (when selection
    (destructuring-bind (first from last to) selection
      (when (<= first row last)
        ;; Give a selected newline a cell, including on otherwise empty lines.
        (when (< row last) (setf text (concatenate 'string text " ")))
        (setf styles (adjust-array (or styles #()) (length text) :initial-element nil))
        (fill styles "[0;30;106m" :start (if (= row first) from 0)
                                  :end (when (= row last) to)))))
  (display-text text out left width (length text) styles))

(defmethod base:update-view-from-analyzer ((view base:view) (buffer base:standard-buffer))
  ;; The null analyzer has no display cache to update.
  nil)

(declaim (ftype function visible-styles form-source complete-symbol complete-answer
                syntax-hint syntax-cache context-symbol lookup-symbol signature indent-for-tab-command))

(defun help-page-size () (max 1 (- (js-oget *terminal* "rows") 2)))

(defmethod base:update-window-from-view ((window terminal-window) (view base:view))
  (let* ((rows (max 3 (js-oget *terminal* "rows")))
         (cols (max 1 (js-oget *terminal* "cols")))
         (help-lines (min (length *help*) (- rows 2)))
         (height (- rows 1 (max 1 help-lines))) (buffer (buffer)) (point (point))
         (lines (c:line-count buffer)) (line (c:line-number point))
         (col (display-text (line-text buffer line) nil 0 most-positive-fixnum
                            (c:cursor-position point)))
         (echo (cond (*help* (first *help*)) (*prompt* (concatenate 'string *message* *answer*))
                     (*hint*) ((plusp (length *message*)) *message*)
                     ((syntax-hint (base:analyzer view))) (t "")))
         (selection (selection))
         (below (if (and *choices* (> height 1)) 1 0)))
    (setf (top window) (min line (max (top window) (- (+ line 1 below) height)))
          (left window) (min col (max (left window) (- (1+ col) cols))))
    (emit
     (with-output-to-string (out)
       (let ((styles (visible-styles (base:analyzer view) (top window)
                                     (min lines (+ (top window) height)))))
         (flet ((csi (s) (write-string *escape* out) (write-string s out)))
           (csi "[?25l") (csi "[H")
           (loop for i from (top window) below (+ (top window) height)
                 do (csi "[K")
                    (cond ((and *choices* (= i (1+ line)))
                           (csi "[7m") (display-text *choices* out 0 cols) (csi "[0m"))
                          ((< i lines)
                           (display-line out (line-text buffer i) i (left window) cols
                                         (and styles (aref styles (- i (top window)))) selection)))
                    (write-char #\Return out) (terpri out))
           (csi "[K") (csi "[7m")
           (display-text (if (> (length *help*) help-lines)
                             " Help: Space for more, C-g to dismiss "
                             (format nil " ~A ~A   L~D C~D   C-x C-c: REPL "
                                     (if (edit:data 'modified (site)) "**" "--")
                                     (name view) (1+ line) col)) out 0 cols)
           (csi "[0m") (write-char #\Return out) (terpri out)
           (csi "[K")
           (let ((end (display-text echo out 0 cols)))
             (when (and *prompt* *hint* (< (+ end 2) cols))
               (csi "[2m") (display-text (concatenate 'string "  " *hint*) out 0 (- cols end))
               (csi "[0m") (format out "~A[~DG" *escape* (1+ end))))
           (loop for text in (rest *help*) repeat (max 0 (1- help-lines))
                 do (write-char #\Return out) (terpri out) (csi "[K")
                    (display-text text out 0 cols))
           (unless *prompt*
             (format out "~A[~D;~DH" *escape* (1+ (- line (top window)))
                     (1+ (- col (left window)))))
           (csi "[?25h")))))))

;;;; Commands. The Cluffer buffer's primary editing site owns point, mark,
;;;; preferred column, insertion stack and search state.

(defun perform (operation &rest arguments)
  (when (and (edit:mark-active-p (site)) (member operation '(edit:insert-item edit:yank edit:delete)))
    (multiple-value-bind (start end) (region)
      (when start
        (cond ((member operation '(edit:insert-item edit:yank))
               ;; Replacement isn't a kill: preserve the insertion stack for yank.
               (edit:delete start end :forward))
              ((eq (first arguments) edit:item)
               (setf arguments (list edit:region :forward)))))))
  (apply #'edit:perform (buffer) operation arguments)
  (when (member operation '(edit:insert-item edit:delete edit:yank))
    (edit:deactivate-mark (site))
    (setf (edit:data 'modified (site)) t)))

(defun extend-selection ()
  ;; Reuse the anchor for transient selections instead of growing the mark stack.
  (unless (edit:mark-active-p (site))
    (let ((mark (edit:mark (site))))
      (if mark
          (progn (edit:move-cursor-to-line mark (c:line (point)) (c:cursor-position (point)))
                 (edit:activate-mark (site)))
          (edit:set-mark (site))))
    (setf (edit:data 'transient (site)) t)))

(defun move (unit direction &optional shifted)
  (cond (shifted (extend-selection))
        ((edit:data 'transient (site)) (edit:deactivate-mark (site))))
  (perform 'edit:move unit direction))

(defun ask (message function &optional completion)
  (setf *message* message *prompt* function *completion* completion *answer* ""))

(defun answer (ch)
  (case (char-code ch)
    (9 (complete-answer))
    ((10 13) (let ((fn *prompt*))
               (setf *prompt* nil *message* "")
               (funcall fn *answer*)))
    ((8 127) (when (plusp (length *answer*))
               (setf *answer* (subseq *answer* 0 (1- (length *answer*))))))
    (otherwise (when (graphic-char-p ch)
                 (setf *answer* (concatenate 'string *answer* (string ch)))))))

(defun evaluate-form (current-p)
  (let* ((*package* repl::*current-package*)
         (*standard-output* (make-string-output-stream))
         (*error-output* *standard-output*)
         (form (let ((*read-eval* nil)) (read-from-string (form-source current-p)))))
    (let ((value (eval form)) (name (repl::defining-name form)))
      (when name
        (pushnew name (edit:data 'definitions (site))))
      (setf *message* (format nil "~A=> ~S" (get-output-stream-string *standard-output*) value)))))

(defun leave-editor ()
  (base:hide-view (base:view *window*))
  (setf (base:view *window*) nil repl::*editor* nil)
  (emit (concatenate 'string *escape* "[?1002l" *escape* "[?1006l" *escape* "[?1049l")))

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
    (ask (format nil "Buffer (~A): " (if previous (name previous) "")) #'switch-buffer :buffer)))

(defun find-file () (ask "Find file: " (lambda (s) (select-view (visit s))) :file))
(defun write-file () (ask "Write file: " #'save :file))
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
       (#\h (move edit:buffer-boundary :forward) (edit:deactivate-mark (site))
            (extend-selection) (move edit:buffer-boundary :backward t))
       (#\k (kill-current-buffer))
       (otherwise (setf *message* "Undefined C-x key"))))))

(defun execute-command (name)
  (let ((command (find name *commands* :test #'string-equal)))
    (unless command (error "Unknown command: ~A" name))
    (funcall command)))

(defun help-lines (text)
  ;; Wrap documentation in terminal cells, without writing raw control codes.
  (let ((width (max 1 (js-oget *terminal* "cols"))) (start 0) (col 0) lines)
    (loop for ch across text for i from 0
          do (when (or (char= ch #\Newline) (> (+ col (cell-width ch col)) width))
               (push (subseq text start i) lines)
               (setf col 0 start (if (char= ch #\Newline) (1+ i) i)))
             (unless (char= ch #\Newline) (incf col (cell-width ch col))))
    (nreverse (cons (subseq text start) lines))))

(defun ask-documentation (kind)
  (let ((default (context-symbol (syntax-cache) kind)))
    (ask (format nil "Describe ~(~A~)~@[ (~A)~]: " kind default)
         (lambda (name)
           (let ((symbol (if (zerop (length name)) default (lookup-symbol name))))
             (unless symbol (error "Unknown symbol: ~A" name))
             (setf *help* (help-lines
                           (format nil "~A: ~A" (or (and (eq kind 'function) (signature symbol)) symbol)
                                   (or (documentation symbol kind) "No documentation available."))))))
         :symbol)))

(defun key (ch)
  (case (char-code ch)
    (0 (perform 'edit:set-mark) (setf (edit:data 'transient (site)) nil *message* "Mark set"))
    (1 (move edit:line-boundary :backward))
    (2 (move edit:item :backward))
    (3 (setf *prefix* :c *message* "C-c"))
    (4 (perform 'edit:delete edit:item :forward))
    (5 (move edit:line-boundary :forward))
    (6 (move edit:item :forward))
    (8 (setf *prefix* :help *message* "C-h  f: function  v: variable"))
    (127 (perform 'edit:delete edit:item :backward))
    (9 (indent-for-tab-command))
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
    (otherwise (when (graphic-char-p ch)
                 (perform 'edit:insert-item ch)))))

(defun mouse (parameters)
  (destructuring-bind (button x y) parameters
    (let* ((height (- (js-oget *terminal* "rows") 2)) (lines (c:line-count (buffer)))
           (top (top *window*)) (row (+ top y -1)))
      (cond ((and (member button '(0 32)) (<= 1 y height) (< row lines) (plusp x))
             (if (= button 32) (extend-selection) (edit:deactivate-mark (site)))
             (let* ((target (+ (left *window*) x -1)) (col 0)
                    (pos (loop for ch across (line-text (buffer) row)
                               while (<= (incf col (cell-width ch col)) target) count t)))
               (edit:move-cursor-to-line (point) row pos)
               (setf (edit:preferred-column (site)) pos)))
            ((and (member button '(64 65)) (> lines height) (plusp height))
             (let* ((new (max 0 (min (- lines height) (+ top (if (= button 64) -3 3)))))
                    (line (max new (min (c:line-number (point)) (+ new height -1)))))
               (setf (top *window*) new)
               (edit:move-cursor-to-line (point) line (min (c:cursor-position (point))
                                                          (c:item-count (c:find-line (buffer) line))))))))))

(defun dispatch (event &optional ch parameter)
  (unless (eq event :draw)
    (when (and (eq event :key) (eql ch #\Space) *help* (> (length *help*) (help-page-size)))
      (setf *help* (nthcdr (help-page-size) *help*))
      (return-from dispatch nil))
    (setf *hint* nil *choices* nil *help* nil)
    (unless *prompt* (setf *message* "")))
  (cond ((eq event :draw) (base:update-window *application* *window*))
        ((eq event :error)
         (setf *prefix* nil *prompt* nil *message* (princ-to-string ch))
         (base:update-window *application* *window*))
        ((eql ch (code-char 7))
         (setf *prefix* nil *prompt* nil *message* "Quit")
         (edit:deactivate-mark (site)))
        (*prompt* (when (eq event :key) (answer ch)))
        ((eq event :mouse) (setf *prefix* nil) (mouse parameter))
        (*prefix*
         (case (prog1 *prefix* (setf *prefix* nil))
           (:x (control-x ch))
           (:help (case (char-downcase ch)
                    (#\f (ask-documentation 'function))
                    (#\v (ask-documentation 'variable))
                    (otherwise (setf *message* "Use C-h f or C-h v"))))
           (:c (if (= (char-code ch) 3) (evaluate-buffer-in-repl)
                   (setf *message* "Undefined C-c key")))))
        ((eq event :csi)
         (let ((shift (eql (second parameter) 2)))
           (case ch
             (#\A (move edit:line :backward shift)) (#\B (move edit:line :forward shift))
             (#\C (move edit:item :forward shift)) (#\D (move edit:item :backward shift))
             (#\H (move edit:line-boundary :backward shift)) (#\F (move edit:line-boundary :forward shift))
             (#\~ (when (eql (first parameter) 3) (key (code-char 4)))))))
        ((eq event :meta)
         (case ch
           (#\f (move edit:word :forward)) (#\b (move edit:word :backward))
           (#\< (move edit:buffer-boundary :backward)) (#\> (move edit:buffer-boundary :forward))
           (#\w (perform 'edit:copy edit:region :forward))
           (#\/ (complete-symbol))
           (#\x (ask "M-x " #'execute-command :command))
           (#\. (ask "Definition: "
                     (lambda (s)
                       (let ((*package* repl::*current-package*) (*read-eval* nil))
                         (select-view (definition (read-from-string s))))) :symbol))
           (otherwise (when (= (char-code ch) 24) (evaluate-form t)))))
        (t (key ch)))
  nil)

(defun start (&optional (target nil supplied-p))
  (select-view (cond ((not supplied-p) (scratch-view))
                     ((symbolp target) (definition target))
                     (t (visit target))))
  (unless repl::*editor*
    (emit (concatenate 'string *escape* "[?1049h" *escape* "[?1006h" *escape* "[?1002h")))
  (setf *prefix* nil *prompt* nil *hint* nil *choices* nil *help* nil *message* "" repl::*editor* #'dispatch))

(setf repl::*ed-entry* #'start)
