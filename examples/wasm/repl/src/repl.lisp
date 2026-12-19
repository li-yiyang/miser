(defpackage #:repl
  (:use #:cl)
  (:export
   #:main
   #:start)
  (:documentation
   "Event-driven browser REPL for the Miser Wasm example.

It follows the design of MISER-INTERNAL/KERNEL/REPL (package prompts, the *,
**, ***, +, ++, +++, /, //, ///, and - history variables, and EVAL-AND-PRINT),
but replaces blocking input with Xterm's ON-DATA callback and uses MISER-TERM
for Unicode terminal cell widths. All output goes through a Gray stream backed
by the browser terminal."))

(in-package #:repl)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require "miser-term")
  (require "miser-gray"))

;;;; JFFI access without requiring the JFFI package at compile time

(defun jffi-function (name)
  "Return the JFFI function named NAME, loaded in the browser world."
  (let ((symbol (find-symbol name "JFFI")))
    (unless (and symbol (fboundp symbol))
      (error "JFFI function ~A is not available; load the jffi module first." name))
    (symbol-function symbol)))

(defun js-eval (source)
  (funcall (jffi-function "EVAL") source))

(defun js-oget (object &rest properties)
  (apply (jffi-function "OGET") object properties))

(defun js-call (function &rest arguments)
  (apply (jffi-function "CALL") function arguments))

(defun js-callback (function)
  (funcall (jffi-function "CALLBACK") function))

(defun js-release (reference)
  (funcall (jffi-function "RELEASE") reference))

;;;; Terminal state

(defparameter *escape* (string (code-char 27)))

(defvar *terminal* nil
  "The JavaScript miserTerminal object supplied by index.html.")

(defvar *on-data* nil
  "The Lisp-to-JavaScript callback registered for terminal input.")

(defvar *on-resize* nil
  "The Lisp-to-JavaScript callback registered for terminal resize events.")

(defvar *line* (make-array 32 :element-type 'character :fill-pointer 0 :adjustable t)
  "The line being edited.")

(defvar *cursor* 0
  "The editing cursor, an index into *LINE*.")

(defvar *history* '()
  "The lines submitted so far, newest first.")

(defvar *history-position* nil
  "The index of the history entry shown in *LINE*, or NIL while editing a new line.")

(defvar *saved-line* ""
  "The line saved when moving into the history.")

(defvar *escape-state* 0
  "Terminal escape parser state: 0 normal, 1 ESC, 2 CSI, 3 SS3.")

(defvar *escape-buffer* (make-array 16 :element-type 'character :fill-pointer 0 :adjustable t)
  "The parameters of a control sequence being read.")

(defvar *current-package* (find-package "CL-USER")
  "The package used by the next form. JFFI callbacks have no dynamic bindings.")

;;;; ED is a separate tape. The entry remains installed while the input
;;;; handler is only active when an editor view is attached to the terminal.

(defvar *ed-entry* nil)
(defvar *editor* nil)
(defvar *definitions* (make-hash-table :test 'eq))

(defun enter-editor (&optional (target nil supplied-p))
  (unless *ed-entry*
    (load "MISER:ED.TAPE" :verbose nil))
  (if supplied-p (funcall *ed-entry* target) (funcall *ed-entry*))
  (values))

(miser-ext:with-unlocked-packages (:cl)
  (setf (symbol-function 'cl:ed) #'enter-editor))

;;;; Output stream backed by the browser terminal

(defclass terminal-stream (miser-gray:fundamental-character-output-stream)
  ((buffer :initform (make-string-output-stream) :reader output-buffer)
   (column :initform 0 :accessor output-column)))

(defun terminal-write (string)
  "Write STRING to the browser terminal."
  (js-call (js-oget *terminal* "write") string)
  nil)

(defun emit (string)
  "Write STRING directly to the terminal and return it."
  (terminal-write string)
  string)

(defun flush-terminal-stream (stream)
  (let ((text (get-output-stream-string (output-buffer stream))))
    (unless (zerop (length text))
      (terminal-write text)))
  nil)

(defmethod miser-gray:stream-write-char ((stream terminal-stream) character)
  (write-char character (output-buffer stream))
  (if (char= character #\Newline)
      (progn
        (setf (output-column stream) 0)
        (flush-terminal-stream stream))
      (setf (output-column stream)
            (+ (output-column stream)
               (miser-term:char-display-width character))))
  character)

(defmethod miser-gray:stream-write-string ((stream terminal-stream) string
                                           &optional (start 0) end)
  (let ((end (or end (length string))))
    (write-string string (output-buffer stream) :start start :end end)
    (let ((newline (position #\Newline string :start start :end end :from-end t)))
      (if newline
          (progn
            (setf (output-column stream)
                  (miser-term:string-display-width string
                                                   :start (1+ newline)
                                                   :end end))
            (flush-terminal-stream stream))
          (setf (output-column stream)
                (+ (output-column stream)
                   (miser-term:string-display-width string
                                                    :start start
                                                    :end end)))))
    string))

(defmethod miser-gray:stream-line-column ((stream terminal-stream))
  (output-column stream))

(defmethod miser-gray:stream-finish-output ((stream terminal-stream))
  (flush-terminal-stream stream))

(defmethod miser-gray:stream-force-output ((stream terminal-stream))
  (flush-terminal-stream stream))

(defmethod miser-gray:stream-clear-output ((stream terminal-stream))
  (get-output-stream-string (output-buffer stream))
  (setf (output-column stream) 0)
  nil)

(defvar *output-stream* (make-instance 'terminal-stream)
  "The Gray stream that writes to the browser terminal.")

;;;; REPL history and evaluation, following src/kernel/repl.lisp

(defun %package-prompt ()
  "Return the shortest name of *CURRENT-PACKAGE*."
  (let ((name (package-name *current-package*)))
    (dolist (nickname (package-nicknames *current-package*) name)
      (when (< (length nickname) (length name))
        (setq name nickname)))))

(defun prompt-string ()
  (format nil "~A> " (%package-prompt)))

(defun %eval-and-print (form output print)
  "Evaluate FORM, update the REPL history variables, and print its values."
  (setq - form)
  (let ((values (multiple-value-list (eval form))))
    (setq +++ ++ ++ + + form
          /// // // / / values
          *** ** ** * * (car values))
    (when print
      (dolist (value values)
        (fresh-line output)
        (prin1 value output))
      (fresh-line output))))

(defun defining-name (form)
  (when (and (consp form)
             (member (car form) '(defun defmacro defgeneric defclass defstruct
                                  defvar defparameter defconstant deftype
                                  define-condition define-symbol-macro)))
    (let ((name (second form)))
      (cond ((symbolp name) name)
            ((eq (car form) 'defstruct) (car name))))))

(defun evaluate-line (line)
  "Print each form's values and return true if the entire submission succeeded."
  (setq *package* *current-package*)
  (let ((*standard-output* *output-stream*)
        (*error-output* *output-stream*))
    (unwind-protect
         (handler-case
             (let ((input (make-string-input-stream line))
                   (end (list 'end)))
               (loop
                 (let* ((start (file-position input))
                        (form (read input nil end)))
                   (when (eq form end) (return t))
                   (%eval-and-print form *standard-output* t)
                   ;; EVAL has no source file. Retain the actual defining form,
                   ;; including spelling and comments, not a printed function.
                   (let ((name (defining-name form)))
                     (when name
                       (setf (gethash name *definitions*)
                             (subseq line start (file-position input))))))))
           (error (condition)
             (fresh-line *output-stream*)
             (format *output-stream* "; Error: ~A~%" condition)
             nil))
      (finish-output *output-stream*)
      (setq *current-package* *package*))))

;;;; Line editing

(defun line-string ()
  ;; COERCE may return the adjustable string itself, which resetting the
  ;; fill pointer would change; keep an independent copy.
  (copy-seq (coerce *line* 'string)))

(defun set-line (string)
  (setf (fill-pointer *line*) 0)
  (loop for character across string
        do (vector-push-extend character *line*))
  (setq *cursor* (length *line*)))

(defun draw-line ()
  "Redraw the prompt and input, placing the cursor with terminal cell widths."
  (let* ((prefix (prompt-string))
         (text (line-string))
         (suffix (subseq text *cursor*))
         (width (miser-term:string-display-width suffix)))
    (emit (concatenate 'string
                       (string #\Return) prefix text *escape* "[K"
                       (if (> width 0)
                           (format nil "~A[~DD" *escape* width)
                           "")))))

(defun insert-character (character)
  (let ((length (length *line*)))
    (vector-push-extend #\Space *line*)
    (loop for index from length downto (1+ *cursor*)
          do (setf (aref *line* index) (aref *line* (1- index))))
    (setf (aref *line* *cursor*) character)
    (incf *cursor*)))

(defun delete-character-at ()
  (let ((length (length *line*)))
    (when (< *cursor* length)
      (loop for index from *cursor* below (1- length)
            do (setf (aref *line* index) (aref *line* (1+ index))))
      (setf (fill-pointer *line*) (1- length)))))

(defun delete-character-before ()
  (when (> *cursor* 0)
    (decf *cursor*)
    (delete-character-at)))

(defun move-history (delta)
  (let* ((count (length *history*))
         (next (cond (*history-position*
                      (+ *history-position* delta))
                     ((< delta 0) 0)
                     (t nil))))
    (when (and next (< next 0))
      (setq next 0))
    (when (and next (>= next count))
      (setq next nil))
    (cond ((null next)
           (when *history-position*
             (setq *history-position* nil)
             (set-line *saved-line*)))
          (t
           (unless *history-position*
             (setq *saved-line* (line-string)))
           (setq *history-position* next)
           (set-line (nth next *history*))))))

(defun remember (line)
  (unless (or (zerop (length line))
              (and *history* (string= line (first *history*))))
    (push line *history*)))

;;;; Escape sequence handling

(defun parse-csi-parameters (&optional (start 0))
  (let ((text (coerce *escape-buffer* 'string))
        (parameters '()))
    (loop for index from start to (length text)
          when (or (= index (length text))
                   (char= (char text index) #\;))
            do (let ((piece (subseq text start index)))
                 (push (if (> (length piece) 0)
                           (parse-integer piece)
                           0)
                       parameters))
               (setq start (1+ index)))
    (nreverse parameters)))

(defun handle-csi (parameters final)
  (when *editor* (return-from handle-csi (funcall *editor* :csi final parameters)))
  (let ((first-parameter (first parameters)))
    (cond ((char= final #\A) (move-history -1) (draw-line))
          ((char= final #\B) (move-history 1) (draw-line))
          ((char= final #\C)
           (when (< *cursor* (length *line*)) (incf *cursor*))
           (draw-line))
          ((char= final #\D)
           (when (> *cursor* 0) (setf *cursor* (1- *cursor*)))
           (draw-line))
          ((char= final #\H)
           (setq *cursor* 0)
           (draw-line))
          ((char= final #\F)
           (setq *cursor* (length *line*))
           (draw-line))
          ((char= final #\~)
           (cond ((member first-parameter '(1 7))
                  (setq *cursor* 0)
                  (draw-line))
                 ((member first-parameter '(4 8))
                  (setq *cursor* (length *line*))
                  (draw-line))
                 ((eql first-parameter 3)
                  (delete-character-at)
                  (draw-line))
                 (t nil)))
          (t nil))))

(defun clear-screen ()
  (emit (concatenate 'string *escape* "[2J" *escape* "[H" *escape* "[?25h")))

(defun redraw-after-resize ()
  (clear-screen)
  (draw-line))

(defun finish-line ()
  (let ((line (line-string)))
    (remember line)
    (setf (fill-pointer *line*) 0)
    (setq *cursor* 0
          *history-position* nil
          *saved-line* "")
    (emit (coerce (list #\Return #\Newline) 'string))
    (when (> (length line) 0)
      (evaluate-line line))
    (unless *editor* (emit (prompt-string)))))

(defun process-character (character)
  "Handle one decoded CHARACTER and update the escape parser state."
  (let ((code (char-code character)))
    (case *escape-state*
      (0
       (cond ((= code 27)
              (setq *escape-state* 1))
             (*editor* (funcall *editor* :key character))
             ((or (= code 13) (= code 10))
              (finish-line))
             ((or (= code 127) (= code 8))
              (delete-character-before)
              (draw-line))
             ((= code 3)
              (emit (concatenate 'string "^C" (string #\Return) (string #\Newline)))
              (setf (fill-pointer *line*) 0)
              (setq *cursor* 0 *history-position* nil *saved-line* "")
              (emit (prompt-string)))
             ((= code 4)
              (when (plusp (length *line*))
                (delete-character-at)
                (draw-line)))
             ((= code 12)
              (clear-screen)
              (draw-line))
             ((or (< code 32) (= code 127))
              nil)
             (t
              (insert-character character)
              (draw-line))))
      (1
       (cond ((= code (char-code #\[))
              (setf (fill-pointer *escape-buffer*) 0)
              (setq *escape-state* 2))
             ((= code (char-code #\O))
              (setq *escape-state* 3))
             (t
              (setq *escape-state* 0)
              (when *editor* (funcall *editor* :meta character)))))
      (2
       (if (char<= #\@ character #\~)
           (progn
             (setq *escape-state* 0)
             ;; SGR mouse: CSI < button ; column ; row M (lowercase m releases).
             (if (and (plusp (length *escape-buffer*)) (char= (char *escape-buffer* 0) #\<))
                 (when (and *editor* (char= character #\M))
                   (funcall *editor* :mouse nil (parse-csi-parameters 1)))
                 (handle-csi (parse-csi-parameters) (char-upcase character))))
           (progn
             (when (or (char<= #\0 character #\9)
                       (char= character #\;)
                       (and (zerop (length *escape-buffer*)) (char= character #\<)))
               (vector-push-extend character *escape-buffer*))
             (setq *escape-state* 2))))
      (3
       (setq *escape-state* 0)
       (handle-csi nil (char-upcase character)))
      (otherwise
       (setq *escape-state* 0)))
    nil))

(defun handle-input-string (data &optional ignored)
  "Process a JavaScript string delivered by Xterm's ON-DATA event.
Xterm's EventEmitter always supplies a second, undefined argument."
  (declare (ignore ignored))
  (handler-case
      (progn
        (loop for character across data do (process-character character))
        (when *editor* (funcall *editor* :draw)))
    (error (condition)
      (setq *escape-state* 0)
      (when *editor*
        (return-from handle-input-string (funcall *editor* :error condition)))
      (emit (format nil "~C~C; Input error: ~A~C~C"
                    #\Return #\Newline condition #\Return #\Newline))
      (setf (fill-pointer *line*) 0)
      (setq *cursor* 0 *escape-state* 0)
      (emit (prompt-string))))
  nil)

(defun handle-resize ()
  "Redraw the prompt and current input after a terminal resize."
  (handler-case (if *editor* (funcall *editor* :draw) (redraw-after-resize))
    (error (condition)
      (emit (format nil "~C~C; Resize error: ~A~%" #\Return #\Newline condition))))
  nil)

;;;; Entry point

(defun main ()
  "Attach the REPL to the xterm terminal supplied by index.html."
  (require "jffi")
  (require "miser-term")
  (require "miser-gray")
  (setq *terminal* (js-oget (js-eval "globalThis") "miserTerminal"))
  (unless *terminal*
    (error "index.html did not define globalThis.miserTerminal."))
  (setq *line* (make-array 32 :element-type 'character :fill-pointer 0 :adjustable t)
        *cursor* 0
        *history* '()
        *history-position* nil
        *saved-line* ""
        *escape-state* 0
        *output-stream* (make-instance 'terminal-stream)
        *current-package* (or (find-package "CL-USER") *package*))
  (setq *on-data* (js-callback #'handle-input-string)
        *on-resize* (js-callback #'handle-resize))
  (js-call (js-oget *terminal* "onData") *on-data*)
  (js-call (js-oget *terminal* "onResize") *on-resize*)
  (js-call (js-oget *terminal* "focus"))
  (clear-screen)
  (draw-line)
  nil)

(defun start ()
  "Alias for MAIN."
  (main))
