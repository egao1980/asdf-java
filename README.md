# asdf-java

An ASDF component that resolves a system's Maven artifacts, transitive
dependencies included, at ASDF load. By default all systems share one
classpath set. It is a low-level helper for JVM bridges (ABCL, OpenLDK, and
others): they take the jar list it gives them. Depends on ASDF/UIOP only.
The sibling of [asdf-python](https://github.com/egao1980/asdf-python).

```lisp
(defsystem "pdf-tools"
  :defsystem-depends-on ("asdf-java")
  :serial t
  :components ((:maven-dependencies "java" :artifacts ("org.apache.pdfbox:pdfbox:3.0.4"))
               (:file "package")
               (:file "pdf")))
```

`(asdf:load-system "pdf-tools")` resolves the artifacts into the set and
writes its classpath. Later loads compare a record file and skip the
resolver. Jars stay in the resolver's own cache (`~/.m2`, coursier's).
A set holds only records and the classpath.

## Resolvers

Resolution (parent POMs, BOMs, scopes, exclusions) is done by a real Maven
resolver:

- `:coursier` (`cs` or `coursier` on `PATH`): `coursier fetch --classpath`. On a version clash, the highest version wins. Other packagings add `-A jar,bundle,<type>` (coursier keeps only jar and bundle by default).
- `:maven` (`mvn`): a generated `pom.xml` and `mvn dependency:build-classpath`. On a version clash, the nearest declaration wins. GitHub's hosted runners ship it.
- `:auto`: coursier when found, else Maven.

## Component options

- `:artifacts ("group:artifact:version" …)`. Coordinates follow Maven's order:
  - `group:artifact:version`: the main jar.
  - `group:artifact:packaging:version`: another packaging (Maven `<type>`, coursier `type=`), e.g. `org.example:fonts:zip:1.0`.
  - `group:artifact:packaging:classifier:version`: a classifier artifact, e.g. `org.lwjgl:lwjgl:jar:natives-linux:3.3.4`. List the main jar too if you need both.

  Pins (`add-set-pins`, the `ADD-PINS` restart) take the same forms; only group, artifact and version count for coursier.
- `:repositories ("https://…")`: extra repositories. Maven Central is always used.
- `:set "name"` (under the set root), `"/abs/path"`, or `:system` (`<system>/.asdf-java-set/`). Default: `"default"`, shared.
- `:optional t`: no resolver or a failed resolve → warning `maven-dependencies-missing`; the system loads without the jars.

## Settings

Read at load: bind the special around `load-system`, or set the variable before Lisp starts.

| Special | Environment | Default |
| --- | --- | --- |
| `*set*` (name or path, overrides `:set`) | `ASDF_JAVA_SET` | component `:set`, then `"default"` |
| `*set-root*` | `ASDF_JAVA_SET_ROOT` | `$XDG_CACHE_HOME/common-lisp/asdf-java/sets/` |
| `*resolver*` `:coursier` / `:maven` / `:auto` | `ASDF_JAVA_RESOLVER` | `:auto` |
| `*repositories*` | `ASDF_JAVA_REPOSITORIES` (space separated) | none |
| `*resolve-policy*` `:resolve` / `:never` | `ASDF_JAVA_RESOLVE_POLICY` | `:resolve` |
| `*resolve-args*` | `ASDF_JAVA_RESOLVE_ARGS` (space separated) | none |
| `*on-conflict*` `:error` / `:split` / `:accept` | `ASDF_JAVA_ON_CONFLICT` | `:error` |
| `*lock-wait*` (seconds, `nil`: for good) | | `600` |
| `*stale-lock-age*` (seconds) | | `3600` |
| `*verbose*` | | `t`: one line per resolve |

## Several images at once

Only one image at a time resolves into a set. The lock is
`<set>/.asdf-java/resolve.lock`, created atomically. Other images wait for
it, then check the record again, so they don't resolve the same thing twice.
After `*lock-wait*` seconds of waiting, they get `set-locked`, with restarts
`wait` and `break-lock`. A lock older than `*stale-lock-age*` was left by a
crashed image and is removed. `with-set-lock` takes the same lock for your
own changes to a set.

## Conflicts

Maven resolvers never fail on a version clash: they pick one version and
carry on. So asdf-java resolves each system in the set on its own too, and
compares that with the joint resolution. Two kinds of change count as a
conflict:

- a direct artifact gets a different version;
- a transitive one gets another major version.

A conflict signals `classpath-conflict`. It lists each change (`system:
group:artifact wanted X, gets Y`) and the systems it clashes with
(`classpath-conflict-owners`). A minor bump, such as 2.0 to 2.1 of a
transitive library, passes.

| Restart | Does | Kept |
| --- | --- | --- |
| `use-separate-set` | Moves the system into a set of its own (default: named after it) | yes: `split-artifacts`, undo with `unsplit-artifacts` |
| `add-pins pins` | Forces versions for the whole set (coursier `-V`, Maven `dependencyManagement`), then resolves again | `set-pins` (setf-able) |
| `use-value coords` | Resolves these artifacts for the system in place of its own | until its declared artifacts change |
| `accept` | Keeps the versions the resolver picked | yes |
| `asdf:retry`, `continue` | Resolves again / loads without | |

```lisp
(let ((asdf-java:*on-conflict* :split)) (asdf:load-system "pdf-tools"))
```

Pins also apply when each system is resolved alone, so a pinned version
counts as what every system asked for.

## For JVM bridges

```lisp
(asdf-java:system-classpath "pdf-tools")   ; → (#P"…/pdfbox-3.0.4.jar" #P"…/fontbox-3.0.4.jar" …)
;; ABCL
(dolist (jar (asdf-java:system-classpath "pdf-tools")) (java:add-to-classpath jar))
;; a JVM process
(asdf-java:set-classpath-string)            ; → "…/pdfbox-3.0.4.jar:…" for -cp
```

## When it fails

| Condition | Restarts |
| --- | --- |
| `resolver-not-found` | `use-value` (`:coursier` / `:maven`) |
| `resolve-failed` (command, exit code, output) | see [Conflicts](#conflicts) |
| `classpath-conflict` | see [Conflicts](#conflicts) |
| `artifacts-not-resolved` (policy `:never`) | `continue`, `resolve` |
| `set-locked` (another image resolving) | `wait`, `break-lock` |

All of them are `asdf-java-error`. `delete-set` only deletes a directory
that has `.asdf-java/`.

## API

- `resolve-artifacts`, `artifacts-resolved-p`, `forget-artifacts`, `set-records`
- `set-directory`, `set-root`, `set-classpath`, `set-classpath-string`, `delete-set`
- `artifacts-set`, `split-artifacts`, `unsplit-artifacts`, `set-splits`, `set-pins`, `add-set-pins`
- `system-classpath`, `system-maven-dependencies`, `with-set-lock`, `ensure-maven-dependencies`, `maven-dependencies-set`
- `resolver`, `find-executable`, `resolve-command`, `maven-pom`, `parse-coordinates`

## Tests

`cl-repo test`. The tests build a small Maven repository on disk (POMs and
placeholder jars) and resolve from it with coursier and with Maven, including
a real `core:1.0` against `core:2.0` conflict. When a tool is missing on the
host, its leg is skipped. Maven downloads its own plugins once.

OCI: `ghcr.io/egao1980/cl-systems/asdf-java:0.3.1`

## License

MIT
