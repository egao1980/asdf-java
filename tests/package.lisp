(defpackage #:asdf-java/tests
  (:use #:cl #:rove)
  (:local-nicknames (#:aj #:asdf-java)))
(in-package #:asdf-java/tests)

(defparameter *fixture-dir*
  (asdf:system-relative-pathname "asdf-java" "tests/fixture/"))

(defun fixture-system (&optional (name "asdf-java-fixture"))
  (or (asdf:find-system name nil)
      (progn (asdf:load-asd (merge-pathnames "asdf-java-fixture.asd" *fixture-dir*))
             (asdf:find-system name))))

(defun dep (name &optional (system "asdf-java-fixture"))
  (asdf:find-component (fixture-system system) name))

(defmacro with-env ((var value) &body body)
  (let ((old (gensym)))
    `(let ((,old (uiop:getenv ,var)))
       (setf (uiop:getenv ,var) ,value)
       (unwind-protect (progn ,@body)
         (setf (uiop:getenv ,var) (or ,old ""))))))

(defun fresh-directory (tag)
  (let ((d (merge-pathnames
            (format nil "asdf-java-test-~A-~36R/" tag
                    (random (expt 36 8) (make-random-state t)))
            (uiop:ensure-directory-pathname (uiop:temporary-directory)))))
    (ensure-directories-exist d)
    d))

(defmacro with-fresh-directory ((var tag) &body body)
  `(let ((,var (fresh-directory ,tag)))
     (unwind-protect (progn ,@body)
       (uiop:delete-directory-tree ,var :validate t :if-does-not-exist :ignore))))

(defun dir= (a b)
  (string= (uiop:native-namestring a) (uiop:native-namestring b)))

;;; A local Maven repository: POMs and placeholder jars (resolvers never
;;; open them). No checksums: neither resolver needs them for file://.

(defparameter *group* "org.asdfjava.test")

(defparameter *artifacts*
  '(("alpha" "1.0")
    ("beta" "1.0")
    ("core" "1.0")
    ("core" "2.0")
    ("core" "2.1")
    ;; old wants core 1, new core 2: a conflict whichever version wins.
    ("old" "1.0" "core:1.0")
    ("new" "1.0" "core:2.0")
    ;; newer wants core 2.1: a minor bump over new's 2.0, no conflict.
    ("newer" "1.0" "core:2.1"))
  "(artifact version [dependency-artifact:version]) in *GROUP*.")

(defun coords (artifact version)
  (format nil "~A:~A:~A" *group* artifact version))

(defun version-directory (repo artifact version)
  (merge-pathnames
   (make-pathname :directory (append '(:relative)
                                     (uiop:split-string *group* :separator ".")
                                     (list artifact version)))
   repo))

(defun write-artifact (repo artifact version &optional dependency)
  (let ((dir (version-directory repo artifact version)))
    (ensure-directories-exist dir)
    (with-open-file (s (merge-pathnames (format nil "~A-~A.pom" artifact version) dir)
                       :direction :output :if-exists :supersede)
      (format s "<project><modelVersion>4.0.0</modelVersion><groupId>~A</groupId><artifactId>~A</artifactId><version>~A</version>"
              *group* artifact version)
      (when dependency
        (destructuring-bind (da dv) (uiop:split-string dependency :separator ":")
          (format s "<dependencies><dependency><groupId>~A</groupId><artifactId>~A</artifactId><version>~A</version></dependency></dependencies>"
                  *group* da dv)))
      (format s "</project>~%"))
    (with-open-file (s (merge-pathnames (format nil "~A-~A.jar" artifact version) dir)
                       :direction :output :if-exists :supersede)
      (format s "placeholder ~A ~A~%" artifact version))))

(defparameter *extra-files*
  '(("core" "2.0" "core-2.0-natives.jar") ("core" "2.0" "core-2.0.zip"))
  "(artifact version file): a classifier jar and another packaging, beside
the main jar in its version directory.")

(defun make-repository (dir)
  (loop for (artifact version dependency) in *artifacts*
        do (write-artifact dir artifact version dependency))
  (loop for (artifact version file) in *extra-files*
        do (with-open-file (s (merge-pathnames file (version-directory dir artifact version))
                              :direction :output :if-exists :supersede)
             (format s "placeholder ~A~%" file)))
  dir)

(defun file-url (dir)
  (let ((native (substitute #\/ #\\ (uiop:native-namestring dir))))
    (format nil "file://~:[~;/~]~A" (uiop:os-windows-p) native)))

(defun maven-test-repo-local ()
  "Maven's local repository for the tests: kept between runs (its plugins
are downloaded once), apart from ~/.m2."
  (uiop:native-namestring
   (merge-pathnames "asdf-java-test-m2/"
                    (uiop:ensure-directory-pathname (uiop:temporary-directory)))))

(defun skip-reason (resolver)
  (case resolver
    (:coursier (unless (or (aj:find-executable "cs") (aj:find-executable "coursier"))
                 "no coursier on this host"))
    (:maven (unless (aj:find-executable "mvn") "no Maven on this host"))))

(defmacro with-test-sets ((root resolver) &body body)
  "Sets under a fresh ROOT, resolving from a fresh local repository with RESOLVER."
  (let ((repo (gensym)))
    `(with-fresh-directory (,root "sets")
       (with-fresh-directory (,repo "repo")
         (make-repository ,repo)
         (let ((aj:*set-root* ,root)
               (aj:*set* nil)
               (aj:*resolver* ,resolver)
               (aj:*resolve-policy* :resolve)
               (aj:*on-conflict* nil)
               (aj:*repositories* (list (file-url ,repo)))
               (aj:*resolve-args* (when (eq ,resolver :maven)
                                    (list (format nil "-Dmaven.repo.local=~A"
                                                  (maven-test-repo-local)))))
               (aj:*verbose* nil))
           (with-env ("ASDF_JAVA_SET" "")
             ,@body))))))

(defun jar-names (classpath)
  "file-namestrings of CLASSPATH, sorted."
  (sort (mapcar #'file-namestring classpath) #'string<))
