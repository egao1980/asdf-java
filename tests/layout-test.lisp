(in-package #:asdf-java/tests)

;;; No resolver needed: paths, settings, commands, records, pins, splits.

(deftest set-directory-resolution
  (let ((aj:*set-root* #p"/tmp/root/") (aj:*set* nil))
    (with-env ("ASDF_JAVA_SET" "")
      (ok (dir= (aj:set-directory) #p"/tmp/root/default/") "default name under the root")
      (ok (dir= (aj:set-directory "pdf") #p"/tmp/root/pdf/") "a name")
      (ok (dir= (aj:set-directory "/opt/sets/x") #p"/opt/sets/x/") "a path string")
      (let ((aj:*set* "shared"))
        (ok (dir= (aj:set-directory) #p"/tmp/root/shared/") "*set*"))
      (with-env ("ASDF_JAVA_SET" "/srv/set")
        (ok (dir= (aj:set-directory) #p"/srv/set/") "$ASDF_JAVA_SET"))))
  (let ((aj:*set-root* nil))
    (with-env ("ASDF_JAVA_SET_ROOT" "")
      (ok (search "asdf-java" (uiop:native-namestring (aj:set-root))) "XDG cache default"))))

(deftest settings
  (let ((aj:*resolver* :maven)) (ok (eq (aj:resolver) :maven)))
  (let ((aj:*resolver* nil))
    (with-env ("ASDF_JAVA_RESOLVER" "coursier") (ok (eq (aj:resolver) :coursier) "env")))
  (let ((aj:*resolver* :gradle)) (ok (signals (aj:resolver) 'aj:asdf-java-error)))
  (let ((aj:*on-conflict* :maybe)) (ok (signals (aj::%on-conflict) 'aj:asdf-java-error)))
  (let ((aj:*repositories* nil))
    (with-env ("ASDF_JAVA_REPOSITORIES" "https://a/ https://b/")
      (ok (equal (aj::%repositories) '("https://a/" "https://b/"))))))

(deftest-parametrize coordinates
    ((text parsed)
     ("g.h:a:1.0" '("g.h" "a" "1.0" "jar" nil))
     ("g:a:zip:1.0" '("g" "a" "1.0" "zip" nil))
     ("g:a:jar:natives:1.0" '("g" "a" "1.0" "jar" "natives")))
  (ok (equal (multiple-value-list (aj:parse-coordinates text)) parsed)))

(deftest-parametrize invalid-coordinates
    ((text) ("g:a") ("g::1") ("g:a:jar::1") ("g:a:jar:natives:x:1") ("g:a:1:"))
  (ok (signals (aj:parse-coordinates text) 'aj:asdf-java-error)))

(deftest commands
  (if (null (skip-reason :coursier))
      (let ((cmd (aj:resolve-command '("g:a:1") :resolver :coursier
                                                :repositories '("file:///r") :pins '("g:b:2")
                                                :args nil)))
        (ok (equal (rest cmd) '("fetch" "--classpath" "-r" "file:///r" "-V" "g:b:2" "g:a:1"))
            "coursier fetch"))
      (ok (signals (aj:resolve-command '("g:a:1") :resolver :coursier :args nil)
            'aj:resolver-not-found)
          "no coursier: resolver-not-found"))
  (let ((pom (aj:maven-pom '("g:a:1") :repositories '("file:///r?x&y") :pins '("g:b:2"))))
    (ok (search "<dependency><groupId>g</groupId><artifactId>a</artifactId><version>1</version></dependency>" pom))
    (ok (search "<url>file:///r?x&amp;y</url>" pom) "XML-escaped")
    (ok (search "<dependencyManagement>" pom) "pins as dependencyManagement"))
  (let ((pom (aj:maven-pom '("g:a:zip:1" "g:c:jar:natives:2") :pins '("g:c:jar:natives:2"))))
    (ok (search "<artifactId>a</artifactId><version>1</version><type>zip</type></dependency>" pom)
        "packaging as <type>")
    (ok (= 2 (count-matches "<version>2</version><classifier>natives</classifier></dependency>" pom))
        "classifier in dependencies and pins; jar needs no <type>"))
  (when (null (skip-reason :coursier))
    (let ((cmd (aj:resolve-command '("g:a:zip:1" "g:c:jar:natives:2") :resolver :coursier
                                                                      :pins '("g:c:jar:natives:2")
                                                                      :args nil)))
      (ok (equal (rest cmd) '("fetch" "--classpath" "-V" "g:c:2" "-A" "jar,bundle,zip"
                              "g:a:1,type=zip" "g:c:2,classifier=natives"))
          "coursier attributes, -A for other packagings, plain pins"))))

(defun count-matches (needle haystack)
  (loop with start = 0
        for pos = (search needle haystack :start2 start)
        while pos
        count t
        do (setf start (1+ pos))))

(deftest jar-keys
  (let ((jar #p"/home/u/.m2/repository/org/asdfjava/test/core/2.0/core-2.0.jar"))
    (ok (string= (aj::%jar-version jar) "2.0"))
    (ok (string= (aj::%display-artifact (aj::%jar-key jar)) "org.asdfjava.test:core"))
    (ok (aj::%direct-key-p (aj::%jar-key jar) "org.asdfjava.test:core:1.0"))
    (ok (not (aj::%direct-key-p (aj::%jar-key jar) "org.other:core:1.0")))
    (ok (aj::%direct-key-p (aj::%jar-key jar) "org.asdfjava.test:core:jar:natives:1.0")
        "a classifier is the same artifact"))
  (let* ((main #p"/r/org/asdfjava/test/core/2.0/core-2.0.jar")
         (natives #p"/r/org/asdfjava/test/core/2.0/core-2.0-natives.jar")
         (map (aj::%version-map (list main natives))))
    (ok (string= (aj::%jar-key main) (aj::%jar-key natives)) "one key for both jars")
    (ok (every (lambda (e) (string= (cdr e) "2.0")) map) "and one version"))
  (ok (string= (aj::%major "33.3.1-jre") "33"))
  (ok (string= (aj::%major "2.0") "2")))

(deftest component
  (let ((base (dep "base")))
    (ok (typep base 'aj:maven-dependencies) ":maven-dependencies resolves through ASDF")
    (ok (equal (aj:maven-dependencies-artifacts base) '("org.asdfjava.test:alpha:1.0")))
    (ok (string= (aj:maven-dependencies-owner base) "asdf-java-fixture/base"))
    (ok (aj:maven-dependencies-optional-p (dep "maybe"))))
  (let ((aj:*set-root* #p"/tmp/root/") (aj:*set* nil))
    (with-env ("ASDF_JAVA_SET" "")
      (ok (dir= (aj::%component-set (dep "base")) #p"/tmp/root/default/") "shared default")
      (ok (dir= (aj::%component-set (dep "local" "asdf-java-fixture/local"))
                (merge-pathnames ".asdf-java-set/" *fixture-dir*))
          ":set :system")
      (ok (dir= (aj::%component-set (dep "named" "asdf-java-fixture/local")) #p"/tmp/root/pdf/"))
      (let ((aj:*set* "all"))
        (ok (dir= (aj::%component-set (dep "named" "asdf-java-fixture/local")) #p"/tmp/root/all/")
            "*set* overrides the component")))))

(deftest pins-and-splits
  (with-fresh-directory (root "pins")
    (let ((aj:*set-root* root) (aj:*set* nil) (shared (merge-pathnames "shared/" root)))
      (with-env ("ASDF_JAVA_SET" "")
        (ok (equal (aj:add-set-pins '("g:a:1" "g:b:1") shared) '("g:a:1" "g:b:1")))
        (ok (equal (aj:add-set-pins '("g:a:2") shared) '("g:b:1" "g:a:2"))
            "a pin replaces one for the same artifact")
        (ok (signals (aj:add-set-pins '("bad") shared) 'aj:asdf-java-error))
        (setf (aj:set-pins shared) nil)
        (ok (null (aj:set-pins shared)))
        (aj::%write-sexp (aj::%record-file shared "sys/java")
                         (aj::%make-record "sys/java" '("g:a:1") nil))
        (let ((target (aj:split-artifacts "sys/java" :set shared)))
          (ok (dir= target (merge-pathnames "sys--java/" root)))
          (ok (dir= (aj:artifacts-set "sys/java" shared) target))
          (ok (null (aj:set-records shared)) "the record leaves the shared set")
          (ok (aj:unsplit-artifacts "sys/java" shared))
          (ok (dir= (aj:artifacts-set "sys/java" shared) shared)))))))

(deftest never-policy
  (with-fresh-directory (root "never")
    (let ((aj:*set-root* root) (aj:*set* nil) (aj:*resolve-policy* :never))
      (with-env ("ASDF_JAVA_SET" "")
        (ok (signals (aj:resolve-artifacts '("g:a:1") :owner "o") 'aj:artifacts-not-resolved))
        (ok (equal (multiple-value-list
                    (handler-bind ((aj:artifacts-not-resolved #'continue))
                      (aj:resolve-artifacts '("g:a:1") :owner "o")))
                   (list (aj:set-directory) nil nil))
            "CONTINUE goes on without")))))

(deftest retry-is-asdf-retry
  (ok (eq 'aj::retry 'asdf:retry) "handlers name the restart as asdf:retry"))
