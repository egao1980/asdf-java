(defpackage #:asdf-java
  (:use #:cl)
  (:import-from #:asdf #:retry)          ; the restart name ASDF itself uses
  (:export
   ;; Settings, read at load time
   #:*set*
   #:*set-root*
   #:*resolver*
   #:*repositories*
   #:*resolve-policy*
   #:*resolve-args*
   #:*on-conflict*
   #:*lock-wait*
   #:*stale-lock-age*
   #:*verbose*
   ;; Classpath sets
   #:set-root
   #:set-directory
   #:set-classpath
   #:set-classpath-string
   #:delete-set
   #:find-executable
   #:resolver
   #:resolve-command
   #:maven-pom
   #:parse-coordinates
   ;; Resolving
   #:resolve-artifacts
   #:artifacts-resolved-p
   #:forget-artifacts
   #:set-records
   #:artifacts-set
   #:split-artifacts
   #:unsplit-artifacts
   #:set-splits
   #:set-pins
   #:add-set-pins
   ;; Restarts
   #:use-separate-set
   #:add-pins
   #:accept
   #:resolve
   #:wait
   #:break-lock
   #:with-set-lock
   ;; ASDF component
   #:maven-dependencies
   #:maven-dependencies-artifacts
   #:maven-dependencies-repositories
   #:maven-dependencies-owner
   #:maven-dependencies-set
   #:maven-dependencies-optional-p
   #:ensure-maven-dependencies
   #:system-classpath
   #:system-maven-dependencies
   ;; Conditions
   #:asdf-java-error
   #:resolver-not-found
   #:resolver-not-found-tried
   #:resolve-failed
   #:resolve-failed-command
   #:resolve-failed-exit-code
   #:resolve-failed-output
   #:resolve-error-owner
   #:resolve-error-set
   #:classpath-conflict
   #:classpath-conflict-changes
   #:classpath-conflict-owners
   #:artifacts-not-resolved
   #:set-locked
   #:set-locked-holder
   #:maven-dependencies-missing
   #:maven-dependencies-missing-cause))
