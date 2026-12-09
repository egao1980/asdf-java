(defsystem "asdf-java"
  :version "0.3.0"
  :description "ASDF component that resolves a system's Maven artifacts into a classpath set shared across systems (coursier or Maven), for JVM bridges"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ()
  :pathname "src"
  :serial t
  :components ((:file "package")
               (:file "sets")
               (:file "component"))
  :in-order-to ((test-op (test-op "asdf-java/tests"))))

(defsystem "asdf-java/tests"
  :depends-on ("asdf-java" "rove")
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "layout-test")
               (:file "resolve-test")
               (:file "lock-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "Tests failed: ~A" (component-name c)))))
