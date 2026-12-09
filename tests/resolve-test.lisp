(in-package #:asdf-java/tests)

;;; Real resolves from a local file:// repository, with coursier and Maven.
;;; A leg is skipped when its tool is missing.

(defmacro with-resolver ((root resolver) &body body)
  `(let ((reason (skip-reason ,resolver)))
     (if reason
         (skip reason)
         (with-test-sets (,root ,resolver) ,@body))))

(defun install-b (&rest handlers)
  "Resolve b's new:1.0; HANDLERS is called with each conflict."
  (handler-bind ((aj:classpath-conflict (lambda (c) (dolist (h handlers) (funcall h c)))))
    (aj:resolve-artifacts (list (coords "new" "1.0")) :owner "b")))

(defun core-in (classpath)
  (find-if (lambda (n) (search "core-" n)) (jar-names classpath)))

(deftest-parametrize shared-set
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (multiple-value-bind (dir cp resolved)
        (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")
      (ok resolved)
      (ok (dir= dir (merge-pathnames "default/" root)) "the shared default set")
      (ok (equal (jar-names cp) '("core-1.0.jar" "old-1.0.jar")) "transitive dependencies")
      (ok (equal (jar-names (aj:set-classpath dir)) (jar-names cp)) "classpath kept in the set")
      (ok (null (nth-value 2 (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")))
          "already resolved: no second resolve")
      (multiple-value-bind (d cp2) (aj:resolve-artifacts (list (coords "alpha" "1.0")) :owner "c")
        (declare (ignore d))
        (ok (equal (jar-names cp2) '("alpha-1.0.jar" "core-1.0.jar" "old-1.0.jar"))
            "a second system shares the set"))
      (ok (search (string (uiop:inter-directory-separator)) (aj:set-classpath-string dir))))))

(deftest-parametrize minor-bump-is-no-conflict
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (aj:resolve-artifacts (list (coords "new" "1.0")) :owner "a")
    (ok (aj:resolve-artifacts (list (coords "newer" "1.0")) :owner "b")
        "core 2.0 against 2.1 resolves without a conflict")))

(deftest-parametrize conflict-detected
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")
    (let ((c (handler-case (install-b) (aj:classpath-conflict (c) c))))
      (ok (typep c 'aj:classpath-conflict))
      (when c
        (ok (equal (aj:classpath-conflict-owners c) '("a")) "names the system it clashes with")
        (ok (find "org.asdfjava.test:core" (aj:classpath-conflict-changes c)
                  :key #'second :test #'string=)
            "names the artifact")))
    (ok (string= (core-in (aj:set-classpath)) "core-1.0.jar") "the set is unchanged")
    (let ((c (handler-case (aj:resolve-artifacts (list (coords "missing" "1.0")) :owner "m")
               (aj:asdf-java-error (c) c))))
      (ok (typep c 'aj:resolve-failed) "a missing artifact is a resolve failure"))))

(deftest-parametrize split-set
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (let ((shared (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")))
      (multiple-value-bind (b cp)
          (install-b (lambda (c) (declare (ignore c)) (invoke-restart 'aj:use-separate-set)))
        (ok (dir= b (aj:set-directory "b")) "b got its own set, named after it")
        (ok (string= (core-in cp) "core-2.0.jar"))
        (ok (string= (core-in (aj:set-classpath shared)) "core-1.0.jar"))
        (ok (equal (mapcar #'car (aj:set-splits shared)) '("b")))
        (ok (null (nth-value 2 (install-b))) "the split is kept: the next load resolves nothing")))))

(deftest-parametrize on-conflict-policies
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (let ((shared (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")))
      (let ((b (let ((aj:*on-conflict* :split)) (install-b))))
        (ok (not (dir= b shared)) ":split splits by itself"))
      (aj:unsplit-artifacts "b" shared)
      (multiple-value-bind (dir cp) (let ((aj:*on-conflict* :accept)) (install-b))
        (ok (dir= dir shared) ":accept stays in the shared set")
        (ok (core-in cp) "with the version the resolver picked")))))

(deftest-parametrize add-pins
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (let ((shared (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")))
      (multiple-value-bind (dir cp)
          (install-b (lambda (c) (declare (ignore c))
                       (invoke-restart 'aj:add-pins (list (coords "core" "2.0")))))
        (ok (dir= dir shared))
        (ok (equal (aj:set-pins shared) (list (coords "core" "2.0"))))
        (ok (string= (core-in cp) "core-2.0.jar") "the pin wins for everyone, so nothing changes")))))

(deftest-parametrize replace-artifacts
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (aj:resolve-artifacts (list (coords "old" "1.0")) :owner "a")
    (multiple-value-bind (dir cp resolved)
        (install-b (lambda (c) (declare (ignore c)) (use-value (list (coords "alpha" "1.0")))))
      (declare (ignore dir))
      (ok resolved)
      (ok (find "alpha-1.0.jar" (jar-names cp) :test #'string=)))
    (ok (null (nth-value 2 (install-b))) "kept while b's declared artifacts stay the same")))

(deftest-parametrize classifier-and-packaging
    ((resolver) (:coursier) (:maven))
  (with-resolver (root resolver)
    (multiple-value-bind (dir cp)
        (aj:resolve-artifacts (list (coords "core" "2.0")
                                    (format nil "~A:core:jar:natives:2.0" *group*)
                                    (format nil "~A:core:zip:2.0" *group*))
                              :owner "a")
      (declare (ignore dir))
      (ok (equal (jar-names cp) '("core-2.0-natives.jar" "core-2.0.jar" "core-2.0.zip"))
          "main jar, classifier jar and zip side by side"))
    (ok (aj:resolve-artifacts (list (coords "new" "1.0")) :owner "b")
        "core 2.0 from another system: same artifact and version, no conflict")
    (multiple-value-bind (dir cp)
        (aj:resolve-artifacts (list (format nil "~A:core:jar:natives:2.0" *group*)) :owner "c"
                              :set "natives-only")
      (declare (ignore dir))
      (ok (equal (jar-names cp) '("core-2.0-natives.jar")) "a classifier alone"))))

(deftest load-system
  (let* ((resolver (cond ((null (skip-reason :coursier)) :coursier)
                         ((null (skip-reason :maven)) :maven)))
         (reason (unless resolver "no coursier or Maven on this host")))
    (if reason
        (skip reason)
        (with-test-sets (root resolver)
          (let ((warned nil))
            (handler-bind ((aj:maven-dependencies-missing
                             (lambda (w) (setf warned t) (muffle-warning w))))
              (asdf:load-system (fixture-system)))
            (ok warned ":optional failure warns")
            (ok (equal (jar-names (aj:system-classpath "asdf-java-fixture"))
                       '("alpha-1.0.jar" "beta-1.0.jar"))))))))
