(in-package #:asdf-java)

;;; One ASDF component per set of Maven artifacts:
;;;
;;;   (defsystem "foo"
;;;     :defsystem-depends-on ("asdf-java")
;;;     :serial t
;;;     :components ((:maven-dependencies "java"
;;;                   :artifacts ("org.apache.pdfbox:pdfbox:3.0.4"))
;;;                  (:file "package")
;;;                  (:file "wrapper")))
;;;
;;; At LOAD-OP it resolves the artifacts (with their dependencies) into the
;;; shared set; a JVM bridge then takes SYSTEM-CLASSPATH.

(defclass maven-dependencies (asdf:component)
  ((artifacts :initarg :artifacts :initform nil :reader maven-dependencies-artifacts
              :documentation "Maven coordinates, group:artifact:version.")
   (repositories :initarg :repositories :initform nil :reader maven-dependencies-repositories
                 :documentation "Extra repository URLs; Maven Central is always used.")
   (set :initarg :set :initform nil
        :documentation "Set for this component: a name under SET-ROOT, a path, or
:SYSTEM for <system>/.asdf-java-set/. *SET* and $ASDF_JAVA_SET override it.
NIL: \"default\", shared with every other system.")
   (optional :initarg :optional :initform nil :reader maven-dependencies-optional-p
             :documentation "T: a failure warns (MAVEN-DEPENDENCIES-MISSING) and the
system loads without the jars.")
   (resolved-set :initform nil :accessor maven-dependencies-set
                 :documentation "Set directory the last LOAD-OP used, or NIL."))
  (:documentation "Maven artifacts a system resolves into a shared classpath set at ASDF load."))

;;; ASDF resolves (:maven-dependencies ...) through ASDF/INTERFACE.
(setf (find-class (intern (symbol-name '#:maven-dependencies) '#:asdf/interface))
      (find-class 'maven-dependencies))

(define-condition maven-dependencies-missing (warning)
  ((component :initarg :component :reader maven-dependencies-missing-component)
   (cause :initarg :cause :reader maven-dependencies-missing-cause))
  (:report (lambda (c s)
             (let ((comp (maven-dependencies-missing-component c)))
               (format s "Optional Maven dependencies ~A of system ~A not available; loading without them.~%  ~A"
                       (asdf:component-name comp)
                       (asdf:component-name (asdf:component-system comp))
                       (maven-dependencies-missing-cause c))))))

(defun maven-dependencies-owner (c)
  "Record key of C: \"<system>/<component path>\"."
  (format nil "~{~A~^/~}" (asdf:component-find-path c)))

(defun %component-set (c)
  "Set directory C uses now."
  (if (or *set* (%env "ASDF_JAVA_SET"))
      (set-directory)
      (let ((v (slot-value c 'set)))
        (set-directory
         (if (eq v :system)
             (merge-pathnames ".asdf-java-set/" (asdf:system-source-directory (asdf:component-system c)))
             v)))))

(defun %ensure (c)
  (setf (maven-dependencies-set c)
        (values (resolve-artifacts (maven-dependencies-artifacts c)
                                   :repositories (maven-dependencies-repositories c)
                                   :set (%component-set c)
                                   :owner (maven-dependencies-owner c)))))

(defun ensure-maven-dependencies (c)
  "Make sure C's artifacts are resolved. → set directory, or NIL when C is
:OPTIONAL and that failed (warning MAVEN-DEPENDENCIES-MISSING)."
  (if (maven-dependencies-optional-p c)
      (handler-case (%ensure c)
        (asdf-java-error (e)
          (warn 'maven-dependencies-missing :component c :cause e)
          nil))
      (%ensure c)))

;;; ASDF plumbing: nothing to compile, no output files. LOAD-OP's input is
;;; the component's record, so the files after it recompile only when its
;;; artifacts change.

(defmethod asdf:component-relative-pathname ((c maven-dependencies)) nil)
(defmethod asdf:input-files ((o asdf:operation) (c maven-dependencies)) nil)
(defun %stamp-files (c)
  (let* ((owner (maven-dependencies-owner c))
         (path (%record-file (artifacts-set owner (%component-set c)) owner)))
    (and (uiop:probe-file* path) (list path))))
(defmethod asdf:input-files ((o asdf:load-op) (c maven-dependencies)) (%stamp-files c))
(defmethod asdf:input-files ((o asdf:load-source-op) (c maven-dependencies)) (%stamp-files c))
(defmethod asdf:output-files ((o asdf:operation) (c maven-dependencies)) (values nil t))
(defmethod asdf:perform ((o asdf:compile-op) (c maven-dependencies)) nil)
(defmethod asdf:perform ((o asdf:load-op) (c maven-dependencies)) (ensure-maven-dependencies c))
(defmethod asdf:perform ((o asdf:load-source-op) (c maven-dependencies)) (ensure-maven-dependencies c))

(defun system-maven-dependencies (system)
  "SYSTEM's :MAVEN-DEPENDENCIES components, in order, nested modules included."
  (%dependencies-components (asdf:find-system system)))

(defun %dependencies-components (component)
  (if (typep component 'maven-dependencies)
      (list component)
      (when (typep component 'asdf:parent-component)
        (loop for child in (asdf:component-children component)
              append (%dependencies-components child)))))

(defun system-classpath (system &optional name)
  "Jars of the set SYSTEM's :MAVEN-DEPENDENCIES component NAME (default: the
first one) resolved into: what ABCL's JAVA:ADD-TO-CLASSPATH or OpenLDK's
classpath takes."
  (let* ((sys (asdf:find-system system))
         (c (if name
                (find name (%dependencies-components sys) :key #'asdf:component-name :test #'string=)
                (first (%dependencies-components sys)))))
    (unless c
      (%fail "System ~A has no :maven-dependencies component~@[ named ~A~]." system name))
    (set-classpath (or (maven-dependencies-set c)
                       (artifacts-set (maven-dependencies-owner c) (%component-set c))))))
