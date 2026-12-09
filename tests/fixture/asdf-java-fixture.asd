;;; Loaded by the tests only (ASDF:LOAD-ASD), not part of the source registry.
(defsystem "asdf-java-fixture"
  :defsystem-depends-on ("asdf-java")
  :serial t
  :components ((:maven-dependencies "base" :artifacts ("org.asdfjava.test:alpha:1.0"))
               (:maven-dependencies "more" :artifacts ("org.asdfjava.test:beta:1.0"))
               (:maven-dependencies "maybe" :artifacts ("org.asdfjava.test:missing:1.0")
                :optional t)))

;;; Resolution only; never loaded.
(defsystem "asdf-java-fixture/local"
  :defsystem-depends-on ("asdf-java")
  :components ((:maven-dependencies "local" :artifacts ("org.asdfjava.test:alpha:1.0") :set :system)
               (:maven-dependencies "named" :artifacts ("org.asdfjava.test:alpha:1.0") :set "pdf")))
