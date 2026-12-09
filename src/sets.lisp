(in-package #:asdf-java)

;;; Maven artifacts for Lisp systems, resolved into a classpath set that
;;; systems share. Uses only ASDF/UIOP; resolution goes to coursier or Maven.
;;; It knows nothing of any JVM bridge (ABCL, OpenLDK, ...): they take the
;;; jar list from SET-CLASSPATH or SYSTEM-CLASSPATH.

;;; Settings. Each NIL special falls back to an environment variable, then
;;; to a default, read when a set is used: bind them around LOAD-SYSTEM.

(defvar *set* nil
  "Classpath set to use: a name (a directory under SET-ROOT) or a directory
pathname. Overrides a component's :SET. NIL: $ASDF_JAVA_SET, then the
component's :SET, then \"default\".")

(defvar *set-root* nil
  "Directory holding named sets. NIL: $ASDF_JAVA_SET_ROOT, then
$XDG_CACHE_HOME/common-lisp/asdf-java/sets/. Jars stay in the resolver's
own cache (~/.m2, coursier's); a set holds records and the classpath.")

(defvar *resolver* nil
  ":COURSIER, :MAVEN or :AUTO (coursier when cs / coursier is on PATH, else
mvn). NIL: $ASDF_JAVA_RESOLVER (coursier, maven, auto), then :AUTO.")

(defvar *repositories* nil
  "Extra Maven repository URLs for every resolve, after the components' own.
NIL: $ASDF_JAVA_REPOSITORIES split on spaces. Maven Central is always there.")

(defvar *resolve-policy* nil
  ":RESOLVE resolves what is missing. :NEVER only checks, signalling
ARTIFACTS-NOT-RESOLVED (for offline or deployed images). NIL:
$ASDF_JAVA_RESOLVE_POLICY (resolve, never), then :RESOLVE.")

(defvar *resolve-args* nil
  "Extra arguments for every resolver command. NIL: $ASDF_JAVA_RESOLVE_ARGS
split on spaces.")

(defvar *on-conflict* nil
  "What a version conflict with other systems in a shared set does. :ERROR
signals CLASSPATH-CONFLICT, whose restarts split, pin or accept. :SPLIT moves
the system into its own set (USE-SEPARATE-SET). :ACCEPT keeps the versions
the resolver picked (ACCEPT). NIL: $ASDF_JAVA_ON_CONFLICT, then :ERROR.")

(defvar *lock-wait* 600
  "Seconds to wait for another image's resolve into the same set before
signalling SET-LOCKED (restarts WAIT, BREAK-LOCK). NIL: wait for good.")

(defvar *stale-lock-age* 3600
  "Seconds after which a resolve lock counts as left by a crashed image and
is removed.")

(defvar *verbose* t
  "T: one line on *STANDARD-OUTPUT* when a set resolves.")

(defun %env (name)
  (let ((v (uiop:getenv name)))
    (and v (plusp (length v)) v)))

(defun %env-list (name)
  (let ((e (%env name)))
    (and e (remove "" (uiop:split-string e :separator " ") :test #'string=))))

(defun %note (control &rest args)
  (when *verbose*
    (format *standard-output* "~&; asdf-java: ~?~%" control args)
    (finish-output *standard-output*)))

(defun %keyword (string)
  (intern (string-upcase string) '#:keyword))

;;; Conditions

(define-condition asdf-java-error (error) ()
  (:documentation "Base class of asdf-java's errors."))

(define-condition asdf-java-simple-error (asdf-java-error simple-error) ())

(defun %fail (control &rest args)
  (error 'asdf-java-simple-error :format-control control :format-arguments args))

(define-condition resolver-not-found (asdf-java-error)
  ((tried :initarg :tried :reader resolver-not-found-tried))
  (:report (lambda (c s)
             (format s "No Maven resolver found. Tried: ~{~A~^, ~}. "
                     (resolver-not-found-tried c))
             (format s "Install coursier or Maven, or set ASDF_JAVA_RESOLVER."))))

(define-condition resolve-failed (asdf-java-error)
  ((command :initarg :command :reader resolve-failed-command)
   (exit-code :initarg :exit-code :reader resolve-failed-exit-code)
   (output :initarg :output :initform "" :reader resolve-failed-output)
   (owner :initarg :owner :initform nil :reader resolve-error-owner)
   (set :initarg :set :initform nil :reader resolve-error-set))
  (:report (lambda (c s)
             (format s "Resolving Maven artifacts~@[ of ~A~] failed with exit code ~A:~%  ~{~A~^ ~}~%~A"
                     (resolve-error-owner c)
                     (resolve-failed-exit-code c)
                     (resolve-failed-command c)
                     (resolve-failed-output c)))))

(define-condition classpath-conflict (asdf-java-error)
  ((owner :initarg :owner :reader resolve-error-owner)
   (set :initarg :set :reader resolve-error-set)
   (changes :initarg :changes :reader classpath-conflict-changes
            :documentation "((owner artifact wanted got) ...): versions a system gets
in the shared set that differ from what it resolves to on its own.")
   (conflicting-owners :initarg :conflicting-owners :reader classpath-conflict-owners))
  (:documentation "Resolving OWNER together with the other systems in a set
changes versions one of them asked for: a different version of a direct
artifact, or another major version of a transitive one. Maven and coursier
pick one version silently; asdf-java compares each system's own resolution
with the joint one.")
  (:report (lambda (c s)
             (format s "Resolving ~A with the other systems in ~A changes versions they asked for:~%"
                     (resolve-error-owner c) (uiop:native-namestring (resolve-error-set c)))
             (format s "~:{  ~A: ~A wanted ~A, gets ~A~%~}" (classpath-conflict-changes c))
             (format s "Clashes with: ~{~A~^, ~}. Restarts: USE-SEPARATE-SET, ADD-PINS, USE-VALUE, ACCEPT."
                     (classpath-conflict-owners c)))))

(define-condition artifacts-not-resolved (asdf-java-error)
  ((owner :initarg :owner :reader resolve-error-owner)
   (set :initarg :set :reader resolve-error-set))
  (:report (lambda (c s)
             (format s "Maven artifacts of ~A are not resolved in ~A, and the resolve policy is :NEVER."
                     (resolve-error-owner c)
                     (uiop:native-namestring (resolve-error-set c))))))

(define-condition set-locked (asdf-java-error)
  ((set :initarg :set :reader resolve-error-set)
   (holder :initarg :holder :reader set-locked-holder
           :documentation "What the lock file says: (:host :lisp), or NIL."))
  (:documentation "Another image has been resolving into the set for longer
than *LOCK-WAIT*. Restarts: WAIT (another *LOCK-WAIT*), BREAK-LOCK.")
  (:report (lambda (c s)
             (format s "~A is locked by another resolve~@[ (~{~(~A~) ~A~^, ~})~]. Restarts: WAIT, BREAK-LOCK."
                     (uiop:native-namestring (resolve-error-set c))
                     (set-locked-holder c)))))

;;; Executables and settings

(defun %path-directories ()
  (loop for dir in (uiop:split-string (or (uiop:getenv "PATH") "")
                                      :separator (string (uiop:inter-directory-separator)))
        when (plusp (length dir))
          collect (uiop:ensure-directory-pathname (uiop:parse-native-namestring dir))))

(defun %executable-file-p (path)
  (and (uiop:probe-file* path)
       (not (uiop:directory-exists-p path))))

(defun find-executable (name)
  "Pathname of the executable NAME on PATH, or NIL. A NAME with a directory
is checked as given."
  (if (or (find #\/ name) (and (uiop:os-windows-p) (find #\\ name)))
      (let ((p (uiop:parse-native-namestring name)))
        (and (%executable-file-p p) p))
      (dolist (dir (%path-directories))
        (dolist (ext (if (uiop:os-windows-p) '(".exe" ".cmd" ".bat" "") '("")))
          (let ((p (uiop:parse-native-namestring
                    (concatenate 'string (uiop:native-namestring dir) name ext))))
            (when (%executable-file-p p)
              (return-from find-executable p)))))))

(defun %coursier ()
  (or (find-executable "cs") (find-executable "coursier")))

(defun %mvn ()
  (find-executable "mvn"))

(defun resolver ()
  "The resolver in effect: :COURSIER or :MAVEN. None found: RESOLVER-NOT-FOUND
with restart USE-VALUE (a resolver keyword)."
  (let ((r (or *resolver*
               (let ((e (%env "ASDF_JAVA_RESOLVER"))) (and e (%keyword e)))
               :auto)))
    (case r
      ((:coursier :maven) r)
      (:auto (cond ((%coursier) :coursier)
                   ((%mvn) :maven)
                   (t (restart-case (error 'resolver-not-found :tried '("cs" "coursier" "mvn"))
                        (use-value (resolver)
                          :report "Use :COURSIER or :MAVEN."
                          :interactive (lambda ()
                                         (format *query-io* "Resolver (:coursier or :maven): ")
                                         (force-output *query-io*)
                                         (let ((*read-eval* nil)) (list (read *query-io*))))
                          resolver)))))
      (t (%fail "Unknown resolver ~S: use :COURSIER, :MAVEN or :AUTO." r)))))

(defun %tool (resolver)
  (let ((p (ecase resolver (:coursier (%coursier)) (:maven (%mvn)))))
    (unless p
      (error 'resolver-not-found
             :tried (ecase resolver (:coursier '("cs" "coursier")) (:maven '("mvn")))))
    (uiop:native-namestring p)))

(defun %resolve-policy ()
  (let ((p (or *resolve-policy*
               (let ((e (%env "ASDF_JAVA_RESOLVE_POLICY"))) (and e (%keyword e)))
               :resolve)))
    (case p
      ((:resolve :never) p)
      (t (%fail "Unknown resolve policy ~S: use :RESOLVE or :NEVER." p)))))

(defun %on-conflict ()
  (let ((p (or *on-conflict*
               (let ((e (%env "ASDF_JAVA_ON_CONFLICT"))) (and e (%keyword e)))
               :error)))
    (case p
      ((:error :split :accept) p)
      (t (%fail "Unknown conflict policy ~S: use :ERROR, :SPLIT or :ACCEPT." p)))))

(defun %resolve-args () (or *resolve-args* (%env-list "ASDF_JAVA_RESOLVE_ARGS")))
(defun %repositories () (or *repositories* (%env-list "ASDF_JAVA_REPOSITORIES")))

;;; Sets

(defun set-root ()
  "Directory holding named sets."
  (uiop:ensure-directory-pathname
   (or *set-root*
       (let ((e (%env "ASDF_JAVA_SET_ROOT"))) (and e (uiop:parse-native-namestring e)))
       (uiop:xdg-cache-home "common-lisp/asdf-java/sets/"))))

(defun %absolute-directory (pathname)
  (let ((d (uiop:ensure-directory-pathname pathname)))
    (if (uiop:absolute-pathname-p d) d (merge-pathnames d (uiop:getcwd)))))

(defun set-directory (&optional set)
  "Directory of SET: a pathname, a path string (it has a separator) or a
name under SET-ROOT. NIL: *SET*, $ASDF_JAVA_SET, then \"default\"."
  (let ((v (or set *set* (%env "ASDF_JAVA_SET") "default")))
    (etypecase v
      (pathname (%absolute-directory v))
      (string
       (if (or (find #\/ v) (find #\\ v))
           (%absolute-directory (uiop:parse-native-namestring v))
           (merge-pathnames (make-pathname :directory (list :relative v)) (set-root)))))))

(defun %meta (dir) (merge-pathnames ".asdf-java/" dir))
(defun %classpath-file (dir) (merge-pathnames "classpath.txt" (%meta dir)))

(defun set-classpath (&optional set)
  "Jars of SET's last resolve, in classpath order: a list of pathnames."
  (let ((f (%classpath-file (set-directory set))))
    (when (uiop:probe-file* f)
      (mapcar #'uiop:parse-native-namestring
              (remove "" (uiop:read-file-lines f) :test #'string=)))))

(defun set-classpath-string (&optional set)
  "SET-CLASSPATH joined with the OS path separator, for -cp / CLASSPATH."
  (format nil (concatenate 'string "~{~A~^" (string (uiop:inter-directory-separator)) "~}")
          (mapcar #'uiop:native-namestring (set-classpath set))))

(defun delete-set (&optional set)
  "Delete SET's directory, if it is a set (it has .asdf-java/). Jars stay in
the resolver's cache. → T when deleted."
  (let ((dir (set-directory set)))
    (when (uiop:directory-exists-p (%meta dir))
      (uiop:delete-directory-tree
       dir :validate (lambda (d) (uiop:directory-exists-p (%meta d))))
      t)))

(defun parse-coordinates (coordinates)
  "Maven coordinates → GROUP, ARTIFACT, VERSION, PACKAGING, CLASSIFIER.
Forms (Maven's order): group:artifact:version,
group:artifact:packaging:version, group:artifact:packaging:classifier:version.
PACKAGING defaults to \"jar\", CLASSIFIER to NIL."
  (let ((parts (uiop:split-string coordinates :separator ":")))
    (unless (and (<= 3 (length parts) 5) (every (lambda (p) (plusp (length p))) parts))
      (%fail "Maven coordinates are group:artifact[:packaging[:classifier]]:version, not ~S."
             coordinates))
    (destructuring-bind (g a &rest more) parts
      (ecase (length more)
        (1 (values g a (first more) "jar" nil))
        (2 (values g a (second more) (first more) nil))
        (3 (values g a (third more) (first more) (second more)))))))

;;; Records: <set>/.asdf-java/<owner>.sexp, one per owner. Each resolve
;;; passes every owner's artifacts, so the set holds one consistent classpath.

(defun %owner-file-name (owner)
  (with-output-to-string (s)
    (loop for ch across owner
          do (cond ((char= ch #\/) (write-string "--" s))
                   ((or (alphanumericp ch) (find ch "._-")) (write-char ch s))
                   (t (write-char #\_ s))))))

(defun %record-file (dir owner)
  (merge-pathnames (make-pathname :name (%owner-file-name owner) :type "sexp") (%meta dir)))

(defun %make-record (owner artifacts repositories)
  (mapc #'parse-coordinates artifacts)
  (list :owner owner :artifacts (copy-list artifacts) :repositories (copy-list repositories)))

;;; Resolve lock: <set>/.asdf-java/resolve.lock, created with O_EXCL
;;; (OPEN :IF-EXISTS NIL), so one image at a time resolves into a set.
;;; The others wait; a lock older than *STALE-LOCK-AGE* was left by a
;;; crashed image and is removed. Same design as asdf-python's venv lock.

(defvar *held-locks* '()
  "Native namestrings of the sets this thread holds the resolve lock of.")

(defun %lock-file (dir)
  (merge-pathnames "resolve.lock" (%meta dir)))

(defun %try-lock (path token)
  (ensure-directories-exist path)
  (with-open-file (s path :direction :output :if-exists nil :if-does-not-exist :create)
    (when s
      (with-standard-io-syntax
          (prin1 (list :token token :host (machine-instance)
                       :lisp (lisp-implementation-type) :time (get-universal-time))
                 s))
      t)))

(defun %lock-age (path)
  "Seconds since PATH was written, or NIL when it is gone."
  (handler-case (- (get-universal-time) (file-write-date path))
    (file-error () nil)))

(defun %remove-lock (path)
  (handler-case (delete-file path)
    (file-error () nil)))

(defun %acquire-lock (dir token)
  (let ((path (%lock-file dir))
        (start (get-universal-time))
        (noted nil))
    (loop
      (when (%try-lock path token)
        (return path))
      (let ((age (%lock-age path)))
        (cond ((null age))                ; released meanwhile: try again
              ((>= age *stale-lock-age*)
               (%note "removing a stale resolve lock on ~A" (uiop:native-namestring dir))
               (%remove-lock path))
              (t
               (unless noted
                 (%note "waiting for another resolve into ~A" (uiop:native-namestring dir))
                 (setf noted t))
               (when (and *lock-wait* (>= (- (get-universal-time) start) *lock-wait*))
                 (restart-case (error 'set-locked :set dir
                                                  :holder (let ((r (%read-record-file path)))
                                                            (and r (list :host (getf r :host)
                                                                         :lisp (getf r :lisp)))))
                   (wait ()
                     :report "Keep waiting."
                     (setf start (get-universal-time)))
                   (break-lock ()
                     :report "Remove the lock and take it."
                     (%remove-lock path))))
               (sleep 0.2)))))))

(defun %release-lock (path token)
  (when (equal (getf (%read-record-file path) :token) token)
    (%remove-lock path)))

(defun call-with-set-lock (set thunk)
  (let* ((dir (set-directory set))
         (key (uiop:native-namestring dir)))
    (if (member key *held-locks* :test #'string=)
        (funcall thunk)
        (let* ((token (format nil "~36R-~36R" (get-universal-time)
                              (random (expt 36 10) (make-random-state t))))
               (path (%acquire-lock dir token))
               (*held-locks* (cons key *held-locks*)))
          (unwind-protect (funcall thunk)
            (%release-lock path token))))))

(defmacro with-set-lock ((&optional set) &body body)
  "Run BODY holding SET's resolve lock: no other image resolves into it
meanwhile. Nested uses for the same set share the lock."
  `(call-with-set-lock ,set (lambda () ,@body)))

(defun %record-matches-p (record stored)
  "STORED was resolved from RECORD's declared artifacts; :EFFECTIVE (what a
USE-VALUE restart put in their place) is not compared."
  (and stored
       (loop for key in '(:owner :artifacts :repositories)
             always (equal (getf record key) (getf stored key)))))

(defun %record-effective (record)
  (getf record :effective (getf record :artifacts)))

(defun %read-record-file (path)
  "The form at PATH, or NIL: missing, or damaged (then it resolves again)."
  (handler-case
      (with-open-file (in path :if-does-not-exist nil)
        (and in (with-standard-io-syntax
                  (let ((*read-eval* nil)) (read in nil nil)))))
    ((or reader-error end-of-file) () nil)))

(defun %write-sexp (path form)
  (let ((tmp (make-pathname :type "tmp" :defaults path)))
    (ensure-directories-exist path)
    (with-open-file (out tmp :direction :output :if-exists :supersede)
      (with-standard-io-syntax (prin1 form out) (terpri out)))
    (uiop:rename-file-overwriting-target tmp path)
    path))

(defun set-records (&optional set)
  "Records in SET: plists (:OWNER :ARTIFACTS :REPOSITORIES [:EFFECTIVE])."
  (let ((dir (%meta (set-directory set))))
    (when (uiop:directory-exists-p dir)
      (remove nil (mapcar #'%read-record-file
                          (uiop:directory-files dir (make-pathname :name :wild :type "sexp")))))))

(defun forget-artifacts (owner &optional set)
  "Drop OWNER's record from SET: later resolves no longer pass its artifacts.
→ T when there was one."
  (let ((path (%record-file (set-directory set) owner)))
    (when (uiop:probe-file* path)
      (delete-file path)
      t)))

;;; Splits: <set>/.asdf-java/split/<owner>.sexp sends OWNER to another set.

(defun %split-file (dir owner)
  (merge-pathnames (make-pathname :directory '(:relative "split")
                                  :name (%owner-file-name owner) :type "sexp")
                   (%meta dir)))

(defun %split-target (dir owner)
  (let ((r (%read-record-file (%split-file dir owner))))
    (and r (uiop:ensure-directory-pathname (uiop:parse-native-namestring (getf r :set))))))

(defun artifacts-set (owner &optional set)
  "Set OWNER's artifacts go to: SET, or the set it was split into."
  (let ((dir (set-directory set)))
    (or (%split-target dir owner) dir)))

(defun split-artifacts (owner &key set target)
  "Send OWNER from SET to TARGET (default: a set named after OWNER under
SET-ROOT) from now on. OWNER's record in SET is dropped. Nothing resolves
yet. → TARGET."
  (let ((dir (set-directory set))
        (target (set-directory (or target (%owner-file-name owner)))))
    (when (equal (uiop:native-namestring dir) (uiop:native-namestring target))
      (%fail "~A cannot be split into the set it is in (~A)." owner (uiop:native-namestring dir)))
    (forget-artifacts owner dir)
    (%write-sexp (%split-file dir owner) (list :owner owner :set (uiop:native-namestring target)))
    target))

(defun unsplit-artifacts (owner &optional set)
  "Undo SPLIT-ARTIFACTS. → T when OWNER was split."
  (let ((path (%split-file (set-directory set) owner)))
    (when (uiop:probe-file* path)
      (delete-file path)
      t)))

(defun set-splits (&optional set)
  "Owners split out of SET: ((owner . set-directory) ...)."
  (let ((dir (merge-pathnames "split/" (%meta (set-directory set)))))
    (when (uiop:directory-exists-p dir)
      (loop for path in (uiop:directory-files dir (make-pathname :name :wild :type "sexp"))
            for r = (%read-record-file path)
            when r
              collect (cons (getf r :owner)
                            (uiop:ensure-directory-pathname
                             (uiop:parse-native-namestring (getf r :set))))))))

;;; Pins: <set>/.asdf-java/pins.txt, group:artifact:version lines every
;;; resolve forces (coursier -V, Maven dependencyManagement).

(defun %pins-file (dir) (merge-pathnames "pins.txt" (%meta dir)))

(defun set-pins (&optional set)
  "Versions every resolve into SET forces, as group:artifact:version."
  (let ((path (%pins-file (set-directory set))))
    (when (uiop:probe-file* path)
      (remove "" (mapcar (lambda (l) (string-trim '(#\Space #\Tab #\Return) l))
                         (uiop:read-file-lines path))
              :test #'string=))))

(defun (setf set-pins) (pins &optional set)
  (mapc #'parse-coordinates pins)
  (let ((path (%pins-file (set-directory set))))
    (cond (pins
           (ensure-directories-exist path)
           (with-open-file (out path :direction :output :if-exists :supersede)
             (dolist (p pins) (write-line p out))))
          ((uiop:probe-file* path) (delete-file path)))
    pins))

(defun add-set-pins (pins &optional set)
  "Add PINS to SET's pins; a pin replaces one for the same group:artifact.
→ all of them."
  (flet ((ga (p) (multiple-value-bind (g a) (parse-coordinates p) (format nil "~A:~A" g a))))
    (setf (set-pins set)
          (append (remove-if (lambda (old) (member (ga old) pins :key #'ga :test #'string=))
                             (set-pins set))
                  pins))))

;;; Commands

(defun %xml (string)
  (with-output-to-string (s)
    (loop for ch across string
          do (case ch
               (#\& (write-string "&amp;" s))
               (#\< (write-string "&lt;" s))
               (#\> (write-string "&gt;" s))
               (#\" (write-string "&quot;" s))
               (t (write-char ch s))))))

(defun %dependency-xml (coordinates)
  (multiple-value-bind (g a v p c) (parse-coordinates coordinates)
    (format nil "<dependency><groupId>~A</groupId><artifactId>~A</artifactId><version>~A</version>~@[<type>~A</type>~]~@[<classifier>~A</classifier>~]</dependency>"
            (%xml g) (%xml a) (%xml v)
            (and (string/= p "jar") (%xml p))
            (and c (%xml c)))))

(defun maven-pom (artifacts &key repositories pins)
  "A pom.xml whose dependencies are ARTIFACTS: REPOSITORIES as <repositories>,
PINS as <dependencyManagement>."
  (with-output-to-string (s)
    (format s "<?xml version=\"1.0\" encoding=\"UTF-8\"?>~%")
    (format s "<project xmlns=\"http://maven.apache.org/POM/4.0.0\">~%")
    (format s "  <modelVersion>4.0.0</modelVersion>~%")
    (format s "  <groupId>asdf-java</groupId><artifactId>resolve</artifactId><version>0</version>~%")
    (when repositories
      (format s "  <repositories>~%")
      (loop for r in repositories for i from 0
            do (format s "    <repository><id>r~D</id><url>~A</url></repository>~%" i (%xml r)))
      (format s "  </repositories>~%"))
    (when pins
      (format s "  <dependencyManagement><dependencies>~%")
      (dolist (p pins) (format s "    ~A~%" (%dependency-xml p)))
      (format s "  </dependencies></dependencyManagement>~%"))
    (format s "  <dependencies>~%")
    (dolist (a artifacts) (format s "    ~A~%" (%dependency-xml a)))
    (format s "  </dependencies>~%</project>~%")))

(defun %coursier-dependency (coordinates)
  "COORDINATES in coursier's syntax: g:a:v[,type=P][,classifier=C]."
  (multiple-value-bind (g a v p c) (parse-coordinates coordinates)
    (format nil "~A:~A:~A~@[,type=~A~]~@[,classifier=~A~]"
            g a v (and (string/= p "jar") p) c)))

(defun %coursier-extra-types (artifacts)
  "Packagings beyond jar / bundle: coursier fetch keeps only those two types
unless -A names more."
  (let ((types '()))
    (dolist (a artifacts (nreverse types))
      (let ((p (nth-value 3 (parse-coordinates a))))
        (unless (member p '("jar" "bundle") :test #'string=)
          (pushnew p types :test #'string=))))))

(defun %coursier-pin (coordinates)
  "-V forces a module's version: g:a:v, whatever the packaging or classifier."
  (multiple-value-bind (g a v) (parse-coordinates coordinates)
    (format nil "~A:~A:~A" g a v)))

(defun resolve-command (artifacts &key (resolver (resolver)) repositories pins
                                    (args (%resolve-args)) pom output)
  "Command list resolving ARTIFACTS to a classpath. :COURSIER prints it;
:MAVEN reads POM (MAVEN-POM's text, written there first) and writes OUTPUT."
  (ecase resolver
    (:coursier
     `(,(%tool :coursier) "fetch" "--classpath"
       ,@(loop for r in repositories append (list "-r" r))
       ,@(loop for p in pins append (list "-V" (%coursier-pin p)))
       ,@(let ((types (%coursier-extra-types artifacts)))
           (when types (list "-A" (format nil "jar,bundle~{,~A~}" types))))
       ,@args ,@(mapcar #'%coursier-dependency artifacts)))
    (:maven
     `(,(%tool :maven) "-q" "-B" "-f" ,(uiop:native-namestring pom)
       "dependency:build-classpath"
       ,(format nil "-Dmdep.outputFile=~A" (uiop:native-namestring output))
       ,@args))))

(defun %run-1 (command)
  "→ stdout, stderr, exit code; a program that is not there gives code -1."
  (unless (find-executable (first command))
    (return-from %run-1 (values "" (format nil "~A: not found" (first command)) -1)))
  (multiple-value-bind (out err code)
      (uiop:run-program command :output :string :error-output :string
                                :ignore-error-status t)
    (values (or out "") (or err "") code)))

(defun %split-classpath (string)
  (mapcar #'uiop:parse-native-namestring
          (remove "" (uiop:split-string (string-trim '(#\Space #\Tab #\Newline #\Return) string)
                                        :separator (string (uiop:inter-directory-separator)))
                  :test #'string=)))

(defun %last-line (string)
  (let ((lines (remove "" (mapcar (lambda (l) (string-trim '(#\Space #\Tab #\Return) l))
                                  (uiop:split-string string :separator '(#\Newline)))
                       :test #'string=)))
    (or (car (last lines)) "")))

(defun %resolve-classpath (dir artifacts repositories pins owner)
  "Jars ARTIFACTS resolve to, with PINS forced. RESOLVE-FAILED on failure."
  (when artifacts
    (let ((resolver (resolver)))
      (flet ((fail (command code out err)
               (error 'resolve-failed :command command :exit-code code
                                      :output (format nil "~A~A" err out) :owner owner :set dir)))
        (ecase resolver
          (:coursier
           (let ((command (resolve-command artifacts :resolver :coursier
                                                     :repositories repositories :pins pins)))
             (multiple-value-bind (out err code) (%run-1 command)
               (unless (eql code 0) (fail command code out err))
               (%split-classpath (%last-line out)))))
          (:maven
           (let* ((work (merge-pathnames "work/" (%meta dir)))
                  (pom (merge-pathnames "pom.xml" work))
                  (output (merge-pathnames "classpath.out" work))
                  (command (resolve-command artifacts :resolver :maven :pom pom :output output)))
             (ensure-directories-exist pom)
             (with-open-file (s pom :direction :output :if-exists :supersede)
               (write-string (maven-pom artifacts :repositories repositories :pins pins) s))
             (when (uiop:probe-file* output) (delete-file output))
             (multiple-value-bind (out err code) (%run-1 command)
               (unless (and (eql code 0) (uiop:probe-file* output))
                 (fail command code out err))
               (%split-classpath (uiop:read-file-string output))))))))))

;;; Conflicts. A jar sits at .../<group path>/<artifact>/<version>/<file>.jar
;;; in both resolvers' caches, so its artifact directory is a key and the
;;; directory below it the version. Each owner's own resolution is compared
;;; with the joint one.

(defun %jar-key (jar)
  (uiop:native-namestring
   (make-pathname :directory (butlast (pathname-directory jar)) :name nil :type nil
                  :version nil :defaults jar)))

(defun %jar-version (jar)
  (car (last (pathname-directory jar))))

(defun %version-map (classpath)
  (mapcar (lambda (jar) (cons (%jar-key jar) (%jar-version jar))) classpath))

(defun %key-directories (key)
  (pathname-directory (uiop:ensure-directory-pathname (uiop:parse-native-namestring key))))

(defun %xml-element (text name)
  "Content of the first <NAME>...</NAME> in TEXT, or NIL."
  (let* ((open (format nil "<~A>" name))
         (start (search open text))
         (end (and start (search (format nil "</~A>" name) text :start2 start))))
    (and end (string-trim '(#\Space #\Tab #\Newline #\Return)
                          (subseq text (+ start (length open)) end)))))

(defun %pom-group (key artifact)
  "groupId of any POM in the version directories under KEY: the project's
own, else its parent's."
  (let ((dir (uiop:ensure-directory-pathname (uiop:parse-native-namestring key))))
    (dolist (version-dir (uiop:subdirectories dir))
      (let ((pom (find-if (lambda (f) (and (equal (pathname-type f) "pom")
                                           (eql 0 (search artifact (pathname-name f)))))
                          (uiop:directory-files version-dir))))
        (when pom
          (let* ((text (uiop:read-file-string pom))
                 (parent-start (search "<parent>" text))
                 (parent-end (and parent-start (search "</parent>" text :start2 parent-start)))
                 (own (if parent-end
                          (concatenate 'string (subseq text 0 parent-start) (subseq text parent-end))
                          text)))
            (return (or (%xml-element own "groupId")
                        (and parent-start
                             (%xml-element (subseq text parent-start parent-end) "groupId"))))))))))

(defun %display-artifact (key)
  "group:artifact for a jar key: the group from the POM beside the jars,
else from what follows repository/ or maven2/ in the path."
  (let* ((dirs (rest (%key-directories key)))
         (artifact (car (last dirs)))
         (group (%pom-group key artifact)))
    (if group
        (format nil "~A:~A" group artifact)
        (let* ((start (position-if (lambda (d) (member d '("repository" "maven2") :test #'string=))
                                   dirs :from-end t))
               (rest (if start (nthcdr (1+ start) dirs) (last dirs 2))))
          (format nil "~{~A~^.~}:~A" (butlast rest) (car (last rest)))))))

(defun %direct-key-p (key coordinates)
  (multiple-value-bind (g a) (parse-coordinates coordinates)
    (let ((tail (append (uiop:split-string g :separator ".") (list a)))
          (dirs (%key-directories key)))
      (and (>= (length dirs) (length tail))
           (equal (last dirs (length tail)) tail)))))

(defun %major (version)
  (let ((end (or (position-if-not #'digit-char-p version) (length version))))
    (if (zerop end) version (subseq version 0 end))))

(defun %conflicts (dir owner owners joint repositories pins)
  "OWNERS: ((owner . artifacts) ...), OWNER's first. → changes ((owner
artifact wanted got) ...) and the owners OWNER clashes with."
  (let ((jmap (%version-map joint))
        (solos '())
        (changes '()))
    (loop for (o . artifacts) in owners
          for solo = (%version-map (%resolve-classpath dir artifacts repositories pins o))
          do (push (cons o solo) solos)
             (loop for (key . wanted) in solo
                   for got = (cdr (assoc key jmap :test #'string=))
                   when (and got (string/= wanted got)
                             (or (some (lambda (c) (%direct-key-p key c)) artifacts)
                                 (string/= (%major wanted) (%major got))))
                     do (push (list o key wanted got) changes)))
    (setf changes (nreverse changes))
    (let ((clashing
            (remove-duplicates
             (remove owner
                     (append
                      (loop for (o) in changes unless (equal o owner) collect o)
                      ;; Whose own resolution has the version OWNER got instead.
                      (loop for (o key nil got) in changes
                            when (equal o owner)
                              append (loop for (other . solo) in solos
                                           when (equal (cdr (assoc key solo :test #'string=)) got)
                                             collect other)))
                     :test #'equal)
             :test #'equal :from-end t)))
      (values (mapcar (lambda (ch) (destructuring-bind (o key wanted got) ch
                                     (list o (%display-artifact key) wanted got)))
                      changes)
              (or clashing
                  (and changes (remove owner (mapcar #'car owners) :test #'equal)))))))

(defun %write-classpath (dir classpath)
  (let ((path (%classpath-file dir)))
    (ensure-directories-exist path)
    (with-open-file (out path :direction :output :if-exists :supersede)
      (dolist (jar classpath) (write-line (uiop:native-namestring jar) out)))
    classpath))

(defun %resolve-set (dir owner artifacts record)
  "Resolve OWNER's ARTIFACTS with every other owner's into DIR; write the
classpath and OWNER's record. A conflict signals CLASSPATH-CONFLICT with
restart ACCEPT. → the classpath."
  (let* ((others (remove owner (set-records dir) :key (lambda (r) (getf r :owner)) :test #'equal))
         (pins (set-pins dir))
         (repositories (remove-duplicates
                        (append (getf record :repositories)
                                (loop for r in others append (getf r :repositories))
                                (%repositories))
                        :test #'string= :from-end t))
         (all (remove-duplicates
               (append (loop for r in others append (%record-effective r)) artifacts)
               :test #'string= :from-end t)))
    (%note "resolving Maven artifacts of ~A into ~A" owner (uiop:native-namestring dir))
    (let ((joint (%resolve-classpath dir all repositories pins owner)))
      (when others
        (multiple-value-bind (changes clashing)
            (%conflicts dir owner
                        (cons (cons owner artifacts)
                              (mapcar (lambda (r) (cons (getf r :owner) (%record-effective r))) others))
                        joint repositories pins)
          (when changes
            (restart-case (error 'classpath-conflict :owner owner :set dir :changes changes
                                                     :conflicting-owners clashing)
              (accept ()
                :report "Keep the versions the resolver picked."
                nil)))))
      (%write-classpath dir joint)
      (%write-sexp (%record-file dir owner)
                   (if (equal artifacts (getf record :artifacts))
                       record
                       (append record (list :effective artifacts))))
      joint)))

(defun %read-coordinates (prompt)
  (format *query-io* prompt)
  (force-output *query-io*)
  (let ((*read-eval* nil))
    (uiop:ensure-list (read *query-io*))))

(defun artifacts-resolved-p (owner artifacts &key repositories set)
  "True when OWNER's ARTIFACTS were resolved in SET, or the set it was split into."
  (let ((dir (artifacts-set owner set)))
    (and (uiop:probe-file* (%classpath-file dir))
         (%record-matches-p (%make-record owner artifacts repositories)
                            (%read-record-file (%record-file dir owner))))))

(defun resolve-artifacts (artifacts &key repositories set (owner "user") force)
  "Resolve Maven ARTIFACTS (\"group:artifact:version\") with REPOSITORIES
into SET (or the set OWNER was split into), unless OWNER's record already
matches. → set directory, its classpath (jar pathnames), and T when a
resolve ran.

A failure signals RESOLVE-FAILED; versions changed by the other systems in
the set signal CLASSPATH-CONFLICT. Restarts:
  RETRY             resolve again
  USE-VALUE coords  resolve these instead (kept until the declared ones change)
  ADD-PINS pins     force versions for the whole set, then resolve again
  USE-SEPARATE-SET  conflict only: move OWNER into a set of its own (kept)
  ACCEPT            conflict only: keep the versions the resolver picked
  CONTINUE          go on without
*ON-CONFLICT* :SPLIT / :ACCEPT pick USE-SEPARATE-SET / ACCEPT itself. With
policy :NEVER: CONTINUE and RESOLVE (resolve anyway). One image at a time
resolves into a set (WITH-SET-LOCK); waiting longer than *LOCK-WAIT*
signals SET-LOCKED."
  (let ((split (%split-target (set-directory set) owner)))
    (when split
      (return-from resolve-artifacts
        (resolve-artifacts artifacts :repositories repositories :set split
                                     :owner owner :force force))))
  (let* ((dir (set-directory set))
         (record (%make-record owner artifacts repositories))
         (effective artifacts))
    (flet ((resolved-p ()
             (and (not force)
                  (uiop:probe-file* (%classpath-file dir))
                  (%record-matches-p record (%read-record-file (%record-file dir owner))))))
    (when (resolved-p)
      (return-from resolve-artifacts (values dir (set-classpath dir) nil)))
    (when (eq (%resolve-policy) :never)
      (restart-case (error 'artifacts-not-resolved :owner owner :set dir)
        (continue ()
          :report "Go on without resolving them."
          (return-from resolve-artifacts (values dir (set-classpath dir) nil)))
        (resolve ()
          :report "Resolve them anyway.")))
    (with-set-lock (dir)
    ;; Another image may have resolved the same while this one waited.
    (when (resolved-p)
      (return-from resolve-artifacts (values dir (set-classpath dir) nil)))
    (loop
      (restart-case
          (handler-bind ((classpath-conflict
                           (lambda (c)
                             (let* ((name (ecase (%on-conflict)
                                            (:error nil)
                                            (:split 'use-separate-set)
                                            (:accept 'accept)))
                                    (r (and name (find-restart name c))))
                               (when r (invoke-restart r))))))
            (return (values dir (%resolve-set dir owner effective record) t)))
        (retry ()
          :report "Resolve again.")
        (use-value (coordinates)
          :report (lambda (s)
                    (format s "Resolve other artifacts for ~A (kept until its declared ones change)." owner))
          :interactive (lambda () (list (%read-coordinates "Coordinates (a string or a list of strings): ")))
          (setf effective (uiop:ensure-list coordinates)))
        (add-pins (pins)
          :report "Force versions for the whole set (group:artifact:version), then resolve again."
          :interactive (lambda () (list (%read-coordinates "Pins, e.g. (\"com.google.guava:guava:33.3.1-jre\"): ")))
          (add-set-pins (uiop:ensure-list pins) dir))
        (use-separate-set (&optional target)
          :test (lambda (c) (or (null c) (typep c 'classpath-conflict)))
          :report (lambda (s) (format s "Move ~A into a set of its own (kept)." owner))
          :interactive (lambda ()
                         (format *query-io* "Set name or path (empty: ~A): " (%owner-file-name owner))
                         (force-output *query-io*)
                         (let ((line (read-line *query-io*)))
                           (list (and (plusp (length line)) line))))
          (let ((target (split-artifacts owner :set dir :target target)))
            (%note "~A moves to its own set ~A" owner (uiop:native-namestring target))
            (return (resolve-artifacts artifacts :repositories repositories :set target
                                                 :owner owner :force force))))
        (continue ()
          :report "Go on without resolving them."
          (return (values dir nil nil)))))))))
