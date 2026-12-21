;;;; Display protocol for Second Climacs windows.
(defpackage #:repl/ed/gui
  (:use #:cl)
  (:local-nicknames (#:base #:second-climacs-base))
  (:export
   #:window #:window-width #:window-height #:window-top #:window-left
   #:window-lines #:register-port #:make-window #:activate-window #:deactivate-window
   #:event #:make-event #:event-kind #:event-key #:event-action #:event-x #:event-y
   #:event-delta #:event-width #:event-height #:event-condition
   #:line #:make-line #:line-role #:line-source #:line-text #:line-styles
   #:line-x #:line-y #:line-width #:line-height #:source-line-height
   #:cursor #:make-cursor #:cursor-x #:cursor-y #:cursor-visible-p
   #:cell-width #:measure-text #:hit-test #:present-lines #:draw-line))

(in-package #:repl/ed/gui)

(defclass window ()
  ((view :initform nil :accessor base:view)
   (width :initarg :width :initform 1 :accessor window-width)
   (height :initarg :height :initform 1 :accessor window-height)
   (top :initform 0 :accessor window-top)
   (left :initform 0 :accessor window-left)
   (lines :initform nil :accessor window-lines)))

(defvar *ports* (make-hash-table))

(defun register-port (keyword class)
  "Register a WINDOW subclass by name. Reloading a port is harmless."
  (check-type keyword keyword)
  (unless (and (symbolp class) (find-class class nil) (subtypep class 'window))
    (error "Not a window class: ~S" class))
  (setf (gethash keyword *ports*) class))

(defun make-window (port)
  (make-instance (or (gethash port *ports*) (error "Unknown editor port: ~S" port))))

(defgeneric activate-window (window send-event)
  (:documentation "Set the dimensions and connect input to SEND-EVENT."))

(defgeneric deactivate-window (window)
  (:documentation "Disconnect input and undo even a partially completed activation."))

;;;; Geometry. Source positions count characters; display coordinates start at zero.
(defstruct line (role :text) source (text "") styles (x 0) (y 0) (width 0) (height 1))
(defstruct event kind key action x y delta width height condition)
(defstruct cursor (x 0) (y 0) (visible-p t))

(defgeneric source-line-height (window source)
  (:documentation "Positive number of display rows occupied by a logical line.")
  (:method (window source) (declare (ignore window source)) 1))

(defgeneric cell-width (window character column)
  (:documentation "Advance at COLUMN, including tab stops and zero-width characters."))

(defgeneric measure-text (window text &optional end))

(defmethod measure-text ((window window) text &optional (end (length text)))
  (loop with x = 0 for i below end
        do (incf x (cell-width window (char text i) x))
        finally (return x)))

(defun hit-test (window x y)
  "Return a logical line number and character offset, or NIL outside text."
  (when (and (<= 0 x) (< x (window-width window)) (<= 0 y) (< y (window-height window)))
    (dolist (line (window-lines window))
      (when (<= (line-y line) y (1- (+ (line-y line) (line-height line))))
        (when (eq (line-role line) :text)
          (let ((target (- x (line-x line))) (col 0))
            (return (values (line-source line)
                            (loop for ch across (line-text line)
                                  while (<= (incf col (cell-width window ch col)) target)
                                  count t)))))))))

(defgeneric draw-line (window line))
(defgeneric present-lines (window lines cursor)
  (:documentation "Replace the entire viewport, drawing LINES and then CURSOR."))
