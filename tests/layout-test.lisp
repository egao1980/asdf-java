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

(deftest coordinates
  (ok (equal (multiple-value-list (aj:parse-coordinates "g.h:a:1.0")) '("g.h" "a" "1.0")))
  (ok (signals (aj:parse-coordinates "g:a") 'aj:asdf-java-error))
  (ok (signals (aj:parse-coordinates "g::1") 'aj:asdf-java-error)))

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
    (ok (search "<dependencyManagement>" pom) "pins as dependencyManagement")))

(deftest jar-keys
  (let ((jar #p"/home/u/.m2/repository/org/asdfjava/test/core/2.0/core-2.0.jar"))
    (ok (string= (aj::%jar-version jar) "2.0"))
    (ok (string= (aj::%display-artifact (aj::%jar-key jar)) "org.asdfjava.test:core"))
    (ok (aj::%direct-key-p (aj::%jar-key jar) "org.asdfjava.test:core:1.0"))
    (ok (not (aj::%direct-key-p (aj::%jar-key jar) "org.other:core:1.0"))))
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
