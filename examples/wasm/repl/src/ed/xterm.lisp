;;;; The REPL already owns xterm.js and its onData/onResize callbacks.
(defpackage #:repl/ed/gui/xterm
  (:use #:cl #:repl/ed/gui)
  (:local-nicknames (#:term #:miser-term))
  (:import-from #:repl #:*terminal* #:*escape* #:emit))

(in-package #:repl/ed/gui/xterm)

(defclass xterm-window (window) ())

(defun update-size (window)
  (setf (window-width window) (max 1 (j:oget *terminal* "cols"))
        (window-height window) (max 1 (j:oget *terminal* "rows"))))

(defun key-gesture (ch)
  (case (char-code ch)
    (0 '(:control #\Space)) (9 :tab) ((10 13) :return) (127 :backspace)
    (otherwise (if (<= 1 (char-code ch) 26)
                   (list :control (code-char (+ 96 (char-code ch)))) ch))))

(defun translate-input (window kind ch parameters)
  (flet ((key (gesture) (make-event :kind :key :key gesture)))
    (case kind
      (:key (key (key-gesture ch)))
      (:meta (key (if (= (char-code ch) 24) '(:control :meta #\x) (list :meta ch))))
      (:csi (let ((name (case ch
                          (#\A :up) (#\B :down) (#\C :right) (#\D :left)
                          (#\H :home) (#\F :end) (#\~ (when (eql (first parameters) 3) :delete)))))
              (when name (key (if (eql (second parameters) 2) (list :shift name) name)))))
      (:mouse (destructuring-bind (button x y) parameters
                (case button
                  ((0 32) (make-event :kind :pointer :action (if (zerop button) :click :drag)
                                      :x (1- x) :y (1- y)))
                  ((64 65) (make-event :kind :scroll :delta (if (= button 64) -3 3))))))
      (:draw (let ((width (j:oget *terminal* "cols")) (height (j:oget *terminal* "rows")))
               (if (and (= width (window-width window)) (= height (window-height window)))
                   (make-event :kind :redraw)
                   (make-event :kind :resize :width width :height height))))
      (:error (make-event :kind :error :condition ch)))))

(defmethod activate-window ((window xterm-window) send-event)
  (update-size window)
  (emit (concatenate 'string *escape* "[?1049h" *escape* "[?1006h" *escape* "[?1002h"))
  (setf repl::*editor*
        (lambda (kind &optional ch parameters)
          (let ((event (translate-input window kind ch parameters)))
            (when event (funcall send-event event))))))

(defmethod deactivate-window ((window xterm-window))
  (setf repl::*editor* nil)
  (emit (concatenate 'string *escape* "[0m" *escape* "[?1002l" *escape* "[?1006l"
                     *escape* "[?1049l" *escape* "[?25h")))

;;;; Text rendering. Only the port emits control sequences.

(defun character-width (ch col)
  (cond ((char= ch #\Tab) (- 2 (mod col 2)))
        ((or (< (char-code ch) 32) (<= 127 (char-code ch) 159)) 1)
        (t (term:char-display-width ch))))

;; Avoid a generic dispatch per character on the Wasm display path.
(defmethod cell-width ((window xterm-window) ch col)
  (character-width ch col))

(defmethod measure-text ((window xterm-window) text &optional (end (length text)))
  (loop with x = 0 for i below end
        do (incf x (character-width (char text i) x))
        finally (return x)))

(defun sgr (style)
  (case style
    (:comment "[0;32m") (:ignored "[0;2m") (:spelling "[0;4;33m")
    (:number "[0;36m") (:string "[0;33m") (:keyword "[0;35m")
    (:operator "[0;1;94m") (:common-lisp "[0;94m") (:error "[0;4;31m")
    (:selection "[0;30;106m") ((:match :mode :choices) "[0;7m")
    (:hint "[0;2m") (otherwise "[0m")))

(defvar *frame*)

(defmethod draw-line ((window xterm-window) line)
  (let* ((text (line-text line)) (styles (line-styles line))
         (left (- (line-x line))) (right (+ left (window-width window)))
         (default (when (member (line-role line) '(:mode :choices)) (line-role line)))
         (style nil) (col 0))
    (format *frame* "~A[~D;1H" *escape* (1+ (line-y line)))
    (loop for ch across text for i from 0
          for size = (character-width ch col) for next = (+ col size)
          for new = (or (and styles (aref styles i)) default)
          while (or (< col right) (zerop size))
          do (when (and (>= col left) (not (eq new style)))
               (write-string *escape* *frame*) (write-string (sgr new) *frame*)
               (setf style new))
             (cond ((< next left))
                   ((or (char= ch #\Tab) (< col left) (> next right))
                    (loop repeat (- (min next right) (max col left))
                          do (write-char #\Space *frame*)))
                   ((or (< (char-code ch) 32) (<= 127 (char-code ch) 159))
                    (write-char #\? *frame*))
                   (t (write-char ch *frame*)))
             (setf col next))
    (when style (write-string *escape* *frame*) (write-string "[0m" *frame*))))

(defmethod present-lines ((window xterm-window) lines cursor)
  ;; Clear the previous frame, including rows vacated by shorter lines.
  (emit (with-output-to-string (*frame*)
          (format *frame* "~A[?25l~A[2J" *escape* *escape*)
          (dolist (line lines) (draw-line window line))
          (when (cursor-visible-p cursor)
            (format *frame* "~A[~D;~DH~A[?25h" *escape* (1+ (cursor-y cursor))
                    (1+ (cursor-x cursor)) *escape*)))))

(register-port :xterm 'xterm-window)
