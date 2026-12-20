;;;; make test-jffi runs both this source and its native-compiled tape in Wasm.
(in-package #:cl-user)

(eval-when (:compile-toplevel)
  (assert (not (find-package :jffi)))
  (assert (not (get-dispatch-macro-character #\# #\j)))
  (require "jffi")
  (assert (miser-ext:package-locked-p :jffi)))

(assert (miser-ext:package-locked-p :jffi))
(assert (not (require :jffi)))
(assert (not (require "jffi")))
(assert (typep j:*console* 'j:console-stream))
(assert (eq (two-way-stream-output-stream *debug-io*) j:*console*))
(assert (not (find-package :dom)))

(assert (eq (find-package :j) (find-package :jffi)))
(assert (find-package :jffi/console))

(let ((obj (j:eval "({a:1,b:{c:2},arr:[10,20]})")))
  (assert (= (j:oget obj "a") 1))
  (assert (j:js-eq (j:oget obj) obj))
  (assert (= (j:oget obj "b" "c") 2))
  (assert (= (j:oget (j:oget obj "b") "c") 2))
  (assert (= (j:oget obj "arr" 1) 20))
  (setf (j:oget obj "b" "c") 9)
  (assert (= (j:oget obj "b" "c") 9))
  (setf (j:oget obj "arr" 0) 77)
  (assert (= (j:oget obj "arr" 0) 77)))

(let ((arr (j:eval "[1,2,3]"))
      (method "push")
      (value 4))
  ;; Dynamic method names and arguments take the fused path.
  (assert (= (j:call (j:oget arr method) value) 4))
  (assert (= (j:oget arr 3) 4)))

;; J:CALL is a function and falls back to FUNCALL for Lisp functions.
(assert (= 3 (j:call #'+ 1 2)))
(assert (= 6 (j:call #'(lambda (x) (* x 2)) 3)))
(let ((identity (j:eval "x=>x")))
  (assert (= 42 (apply #'j:call identity '(42))))
  (assert (= 42 (funcall #'j:call identity 42))))

(j:eval "globalThis.jffiTest = {inner:{n:10,add(x){this.n+=x;return this.n}}}")
(let ((delta 5))
  (assert (= (j:call (j:oget (j:oget #j:globalThis "jffiTest") "inner" "add") delta)
             15)))

;; General argument forms resolve the receiver before evaluating arguments.
(j:eval "globalThis.jffiOrder = ''; globalThis.jffiOwner = {get receiver() { jffiOrder+='r'; return {x:42,get method(){ jffiOrder+='m';return function(){return this.x} }} }}")
(assert (= 42 (j:call #j:jffiOwner:receiver:method
                      (j:eval "jffiOrder+='a'"))))
(assert (equal #j:jffiOrder "rma"))

(assert (j:instanceof (j:new #j:Date 2026 0 1) #j:Date))

(let ((add (j:callback #'+))
      (twice (j:lambda (n) (j:call #j:Math:floor (* 2 n)))))
  (assert (= (j:call add 3 4) 7))
  (assert (= (j:call twice 4) 8))
  (assert (= 10 (j:call (j:lambda () (j:call add 6 4)))))
  (let ((probe (j:lambda (object label number)
                  (if (and (= (j:oget object "x") 5)
                           (equal label "cat")
                           (= number 9))
                      1 0))))
    ;; Reference, string and number arguments arrive in one batch.
    (assert (= (j:call probe (j:eval "({x:5})") "cat" 9) 1))
    (j:release probe))
  (j:release add)
  (j:release twice))

(let* ((arr (j:eval "[10,20,30]"))
       (mapped (j:call (j:oget arr "map")
                       (j:lambda (x i a)
                         (if (j:instanceof a #j:Array) (+ x i) -1)))))
  (assert (= (j:oget mapped 0) 10))
  (assert (= (j:oget mapped 1) 21))
  (assert (= (j:oget mapped 2) 32)))

(let ((obj (j:new #j:Object)))
  (j:release obj)
  (j:release obj)
  (assert (handler-case (progn (j:typeof obj) nil)
            (j:js-error () t))))

(dotimes (i 2000)
  (let ((obj (j:new #j:Object)))
    (setf (j:oget obj "i") i)
    (j:release obj)))
(miser-ext:gc :full t)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (require "jffi-dom")
  (assert (miser-ext:package-locked-p :jffi/dom)))
(assert (eq (find-package :jffi/dom) (find-package :dom)))
(assert (fboundp 'dom:?))
(when (j:eval "typeof document !== 'undefined'")
  (let ((div (dom:create-div :text "host tape")))
    (assert (equal (j:oget div "textContent") "host tape"))
    (assert (dom:? "body"))))
(assert (not (null (find-symbol "QUERY-SELECT-ALL!" :jffi/dom))))

(format t "~&PASS jffi~%")
