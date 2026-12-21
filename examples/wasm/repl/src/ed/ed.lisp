;;;; Second Climacs editor for the Wasm REPL. Loaded only by CL:ED.

(defpackage #:repl/ed
  (:use #:cl #:repl/ed/gui)
  (:local-nicknames
   (#:base #:second-climacs-base)
   (#:cmd  #:second-climacs-command)
   (#:edit #:text.editing)
   (#:c    #:cluffer)
   (#:ip   #:incrementalist))
  (:export
   #:window #:window-width #:window-height #:window-top #:window-left
   #:window-lines #:register-port #:make-window #:activate-window #:deactivate-window
   #:event #:make-event #:event-kind #:event-key #:event-action #:event-x #:event-y
   #:event-delta #:event-width #:event-height #:event-condition
   #:line #:make-line #:line-role #:line-source #:line-text #:line-styles
   #:line-x #:line-y #:line-width #:line-height #:source-line-height
   #:cursor #:make-cursor #:cursor-x #:cursor-y #:cursor-visible-p
   #:cell-width #:measure-text #:hit-test #:present-lines #:draw-line
   #:define-command #:bind-key #:unbind-key #:command-names #:execute-command
   #:insert-text #:dispatch-event
   #:*port* #:start #:quit #:current-window #:current-view #:buffer #:site #:point))

(in-package #:repl/ed)

(defstruct ui prefix prompt label (answer "") (message "") hint choices help completion)

(defvar *application* (make-instance 'base:application))
(defvar *port* :xterm)
(defvar *window* nil)
(defvar *ui* (make-ui))

;;;; A command is a callable Second Climacs generic function. Keep its symbol
;;;; in both tables, so redefining a command also updates existing bindings.

(defvar *commands* (make-hash-table :test 'equalp))
(defvar *keymap* (make-hash-table :test 'equal))

(defun register-command (name)
  (let ((old (gethash (symbol-name name) *commands*)))
    (when (and old (not (eq old name)))
      (error "Command name already registered by ~S" old))
    (setf (gethash (symbol-name name) *commands*) name)))

(defmacro define-command (name () &body body)
  "Define a zero-argument command available by name and through key bindings."
  ;; This pin exports no symbols and its invocation helpers are incomplete.
  `(progn
     (cmd::define-command ,name () ,@body)
     (register-command ',name)))

(defun command-names ()
  (loop for name being the hash-keys of *commands* collect (string-downcase name)))

(defun find-command (name)
  (let ((command (gethash (string name) *commands*)))
    (unless (and command (or (stringp name) (eq command name)))
      (error "Unknown command: ~A" name))
    command))

(defun execute-command (name)
  (funcall (find-command name)))

(defun bind-key (keys name)
  "Bind a nonempty list of gestures, creating missing prefix maps."
  (check-type keys cons)
  (let ((map *keymap*) (command (find-command name)))
    (loop for (key . rest) on keys for old = (gethash key map)
          do (cond ((null rest)
                    (when (hash-table-p old) (error "Key is a prefix: ~S" keys))
                    (setf (gethash key map) command))
                   ((hash-table-p old) (setf map old))
                   (old (error "Not a prefix key: ~S" key))
                   (t (setf map (setf (gethash key map) (make-hash-table :test 'equal)))))))
  name)

(defun unbind-key (keys)
  "Remove a binding and prune empty prefix maps."
  (check-type keys cons)
  (labels ((remove-key (map keys)
             (let* ((key (first keys)) (next (gethash key map)))
               (cond ((null (rest keys)) (remhash key map))
                     ((hash-table-p next)
                      (prog1 (remove-key next (rest keys))
                        (when (zerop (hash-table-count next)) (remhash key map))))))))
    (remove-key *keymap* keys)))

(defun current-window () *window*)
(defun current-view () (and *window* (base:view *window*)))
(defun site () (base:site (current-view)))
(defun point () (edit:point (site)))
(defun buffer () (base:buffer (base:analyzer (current-view))))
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

(defun reset-scratch (site)
  ;; Keep the same Cluffer buffer and point. Clearing scratch isn't a kill.
  (let ((point (edit:point site)))
    (unless (and (c:beginning-of-buffer-p point) (c:end-of-buffer-p point))
      (edit:delete point edit:buffer :forward))
    (edit:insert-items point *scratch-tip*)
    (edit:deactivate-mark site)
    (setf (edit:preferred-column site) 0
          (edit:data 'definitions site) nil
          (edit:data 'modified site) nil)))

(defun scratch-view ()
  (or (find "*Scratch*" (base:views *application*) :key #'name :test #'equal)
      (let ((view (make-view "*Scratch*")))
        (reset-scratch (base:site view))
        view)))

(defun select-view (view)
  (when (current-view) (base:hide-view (current-view)))
  (setf (base:view *window*) view
        (window-lines *window*) nil
        (window-top *window*) 0 (window-left *window*) 0)
  (when view
    (setf (base:views *application*) (cons view (remove view (base:views *application*))))
    (base:expose-view view *window*)))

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

(defun buffer-line-text (buffer number)
  (coerce (c:items (c:find-line buffer number)) 'string))

(defun write-buffer (stream &optional (buffer (buffer)))
  (dotimes (i (c:line-count buffer))
    (unless (zerop i) (terpri stream))
    (write-string (buffer-line-text buffer i) stream)))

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
          (ui-message *ui*) (format nil "Wrote ~A" path))))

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

;;;; Compose only the visible part of the view.

(defconstant +tab-width+ 2)

(defun label-line (window role y text)
  (make-line :role role :y y :text text :width (measure-text window text)))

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

(defun populate-line (window line text styles selection)
  (let ((row (line-source line)))
    (when selection
      (destructuring-bind (first from last to) selection
        (when (<= first row last)
          ;; A selected newline occupies a cell, even on an empty line.
          (when (< row last) (setf text (concatenate 'string text " ")))
          (setf styles (adjust-array (or styles #()) (length text) :initial-element nil))
          (fill styles :selection :start (if (= row first) from 0)
                                  :end (when (= row last) to)))))
    (setf (line-text line) text (line-styles line) styles
          (line-width line) (measure-text window text))))

(defmethod base:update-view-from-analyzer ((view base:view) (buffer base:standard-buffer))
  ;; The null analyzer has no display cache to update.
  nil)

(declaim (ftype function visible-styles form-source complete-symbol complete-answer
                syntax-hint syntax-cache context-symbol lookup-symbol signature indent-for-tab-command))

(defun help-page-size () (max 1 (- (window-height *window*) 2)))

(defun rows-for (window row)
  (let ((height (source-line-height window row)))
    (check-type height (integer 1 *))
    height))

(defun first-fitting-row (window row height)
  ;; Work backwards no farther than one viewport, even after a large jump.
  (loop with remaining = (- height (rows-for window row))
        while (and (plusp row) (plusp remaining))
        do (decf remaining (rows-for window (1- row)))
           (when (minusp remaining) (return row))
           (decf row)
        finally (return row)))

(defun layout-rows (window top count height)
  (loop with y = 0 for row from top below count
        for size = (min (- height y) (rows-for window row)) while (< y height)
        collect (make-line :source row :y y :height size :x (- (window-left window)))
        do (incf y size)))

(defun compose-body (window view height row col)
  (let* ((count (c:line-count (buffer)))
         (below (if (and (ui-choices *ui*) (> height 1)) 1 0))
         (top (max (min row (window-top window)) (first-fitting-row window row (- height below)))))
    (setf (window-top window) top
          (window-left window) (max (min col (window-left window))
                                    (- (1+ col) (window-width window))))
    (let* ((lines (layout-rows window top count height))
           (styles (visible-styles (base:analyzer view) top (+ top (length lines))))
           (selection (selection))
           (current (find row lines :key #'line-source))
           (y (+ (line-y current) (line-height current))))
      (dolist (line lines)
        (let ((i (line-source line)))
          (populate-line window line (buffer-line-text (buffer) i)
                         (and styles (aref styles (- i top))) selection)))
      ;; An overlay replaces the physical row beneath point, even at EOF.
      (when (and (ui-choices *ui*) (< y height))
        (let ((covered (find y lines :key #'line-y)))
          (when covered
            (incf (line-y covered))
            (when (zerop (decf (line-height covered))) (setf lines (delete covered lines))))
          (push (label-line window :choices y (ui-choices *ui*)) lines)))
      (values lines (make-cursor :x (- col (window-left window)) :y (line-y current))))))

(defun echo-line (window y cursor view)
  (let* ((prompt (ui-prompt *ui*))
         (text (cond (prompt (concatenate 'string (ui-label *ui*) (ui-answer *ui*)))
                     ((ui-hint *ui*))
                     ((plusp (length (ui-message *ui*))) (ui-message *ui*))
                     ((syntax-hint (base:analyzer view))) (t "")))
         (end (measure-text window text))
         (hint (and prompt (ui-hint *ui*) (< (+ end 2) (window-width window))))
         (line (label-line window :echo y (if hint (concatenate 'string text "  " (ui-hint *ui*)) text))))
    (when hint
      (let ((styles (make-array (length (line-text line)) :initial-element nil)))
        (setf (line-styles line) (fill styles :hint :start (length text)))))
    (when prompt
      (setf (line-x line) (min 0 (- (window-width window) end 1))
            (cursor-x cursor) (+ end (line-x line))
            (cursor-y cursor) y))
    line))

(defmethod base:update-window-from-view ((window window) (view base:view))
  (let* ((rows (window-height window))
         (help (ui-help *ui*))
         (echo-rows (min (max 1 (length help)) (max 0 (- rows 1)) (help-page-size)))
         (mode-p (>= rows 3))
         (height (- rows echo-rows (if mode-p 1 0)))
         (row (c:line-number (point)))
         (col (measure-text window (buffer-line-text (buffer) row) (c:cursor-position (point)))))
    (multiple-value-bind (lines cursor) (compose-body window view height row col)
      (when mode-p
        (push (label-line window :mode height
                          (if (> (length help) echo-rows)
                              " Help: Space for more, C-g to dismiss "
                              (format nil " ~A ~A   L~D C~D   C-x C-c: REPL "
                                      (if (edit:data 'modified (site)) "**" "--")
                                      (name view) (1+ row) col))) lines))
      (cond (help
             (loop for text in help for y from (- rows (max 1 echo-rows)) below rows
                   do (push (label-line window :help y text) lines))
             (when (= rows 1) (setf (cursor-visible-p cursor) nil)))
            ((or (plusp echo-rows) (ui-prompt *ui*))
             (push (echo-line window (1- rows) cursor view) lines)))
      (when (and (= rows 1) (or help (ui-prompt *ui*))) (setf lines (list (first lines))))
      (setf (window-lines window) (sort lines #'< :key #'line-y))
      (present-lines window (window-lines window) cursor))))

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

(defun insert-text (text)
  "Insert TEXT at point, replacing an active selection as typing would."
  (loop for ch across text do (perform 'edit:insert-item ch)))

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
  (setf (ui-label *ui*) message (ui-prompt *ui*) function
        (ui-completion *ui*) completion (ui-answer *ui*) ""))

(defun answer (key)
  (let ((text (ui-answer *ui*)))
    (cond ((eq key :tab) (complete-answer))
          ((eq key :return)
           (let ((fn (ui-prompt *ui*)))
             (setf *ui* (make-ui))
             (funcall fn text)))
          ((or (eq key :backspace) (equal key '(:control #\h)))
           (when (plusp (length text))
             (setf (ui-answer *ui*) (subseq text 0 (1- (length text))))))
          ((and (characterp key) (graphic-char-p key))
           (setf (ui-answer *ui*) (concatenate 'string text (string key)))))))

(defun leave-editor ()
  (when *window*
    (let ((window *window*))
      (unwind-protect (select-view nil)
        (setf *window* nil *ui* (make-ui))
        (deactivate-window window)))))

(define-command quit ()
  (when *window*
    (leave-editor)
    (repl::resume-prompt)))

(defun move-pointer (x y drag-p)
  (multiple-value-bind (row pos) (hit-test *window* x y)
    (when (and row (< row (c:line-count (buffer))))
      ;; A highlighted newline has a display cell, but is not a buffer item.
      (setf pos (min pos (c:item-count (c:find-line (buffer) row))))
      (if drag-p (extend-selection) (edit:deactivate-mark (site)))
      (edit:move-cursor-to-line (point) row pos)
      (setf (edit:preferred-column (site)) pos))))

(defun scroll-window (delta)
  (let* ((height (max 1 (- (window-height *window*) 2)))
         (count (c:line-count (buffer)))
         (top (max 0 (min (first-fitting-row *window* (1- count) height)
                          (+ (window-top *window*) delta))))
         (last (line-source (car (last (layout-rows *window* top count height)))))
         (row (max top (min (c:line-number (point)) last))))
    (setf (window-top *window*) top)
    (edit:move-cursor-to-line (point) row (min (c:cursor-position (point))
                                              (c:item-count (c:find-line (buffer) row))))))

(defun handle-key (key)
  (let* ((prefix (ui-prefix *ui*))
         (binding (gethash key (or prefix *keymap*))))
    (setf (ui-prefix *ui*) nil)
    (cond ((hash-table-p binding)
           (setf (ui-prefix *ui*) binding
                 (ui-message *ui*) (cond ((equal key '(:control #\x)) "C-x")
                                         ((equal key '(:control #\c)) "C-c")
                                         ((equal key '(:control #\h)) "C-h  f: function  v: variable")
                                         (t (format nil "~S ..." key)))))
          (binding (execute-command binding))
          ((and (null prefix) (characterp key) (graphic-char-p key))
           (perform 'edit:insert-item key))
          (t (setf (ui-message *ui*) "Undefined key")))))

(defun handle-input (event)
  (let ((key (event-key event)))
    (when (and (eql key #\Space) (> (length (ui-help *ui*)) (help-page-size)))
      (setf (ui-help *ui*) (nthcdr (help-page-size) (ui-help *ui*)))
      (return-from handle-input))
    (setf (ui-hint *ui*) nil (ui-choices *ui*) nil (ui-help *ui*) nil (ui-message *ui*) "")
    (cond ((equal key '(:control #\g))
           (setf *ui* (make-ui :message "Quit"))
           (edit:deactivate-mark (site)))
          ((ui-prompt *ui*) (when key (answer key)))
          ((eq (event-kind event) :key) (handle-key key))
          (t (setf (ui-prefix *ui*) nil)
             (case (event-kind event)
               (:pointer (move-pointer (event-x event) (event-y event) (eq (event-action event) :drag)))
               (:scroll (scroll-window (event-delta event))))))))

(defun dispatch-event (window event)
  "Process input now; draw once on the port's next redraw event."
  (when (and window (eq window *window*))
    (case (event-kind event)
      ((:redraw :resize :error)
       (case (event-kind event)
         (:resize (setf (window-width window) (max 1 (event-width event))
                        (window-height window) (max 1 (event-height event))))
         (:error (setf *ui* (make-ui :message (princ-to-string (event-condition event))))))
       ;; A broken renderer must not re-enter the same error/redraw path.
       (handler-case (base:update-window *application* window)
         (error (condition) (leave-editor) (error condition))))
      (otherwise
       (handler-case (handle-input event)
         (error (condition)
           (unless *window* (error condition))
           (setf *ui* (make-ui :message (princ-to-string condition))))))))
  nil)

(defun start (&optional (target nil supplied-p))
  "Open the selected port on scratch, a symbol's definition or a file."
  ;; Resolve before changing terminal modes or detaching the current view.
  (let ((view (cond ((not supplied-p) (scratch-view))
                    ((symbolp target) (definition target))
                    (t (visit target)))))
    (setf *ui* (make-ui))
    (if *window*
        (select-view view)
        (let ((window (make-window *port*)) (active nil))
          (setf *window* window)
          (unwind-protect
               (progn (select-view view)
                      (activate-window window (lambda (event) (dispatch-event window event)))
                      (setf active t))
            (unless active (leave-editor))))))
  *window*)

(setf repl::*ed-entry* #'start)
