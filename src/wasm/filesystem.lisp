;;; Only the browser world has these hosts and the flat module directory.
(setf (logical-pathname-translations "MISER") '(("**;*.*.*" "/miser/**/*.*"))
      (logical-pathname-translations "OPFS") '(("**;*.*.*" "/opfs/**/*.*")))
(push #p"/miser/" miser-ext:*module-directories*)
