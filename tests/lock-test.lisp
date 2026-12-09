(in-package #:asdf-java/tests)

;;; Resolve lock (no resolver needed).

(defun write-lock (dir)
  "Pretend another image holds DIR's resolve lock."
  (let ((path (aj::%lock-file dir)))
    (ensure-directories-exist path)
    (with-open-file (s path :direction :output :if-exists :supersede)
      (with-standard-io-syntax
        (prin1 (list :token "someone-else" :host "elsewhere" :lisp "SBCL" :time 0) s)))
    path))

(deftest set-lock
  (with-fresh-directory (dir "lock")
    (let ((aj:*verbose* nil))
      (ok (eq (aj:with-set-lock (dir) :ran) :ran))
      (ok (not (uiop:probe-file* (aj::%lock-file dir))) "released after the body")
      (ok (eq (aj:with-set-lock (dir) (aj:with-set-lock (dir) :nested)) :nested)
          "nested use of one set shares the lock")
      (let ((path (write-lock dir)))
        (let ((aj:*lock-wait* 0) (aj:*stale-lock-age* 3600))
          (let ((c (handler-case (aj:with-set-lock (dir) :ran) (aj:set-locked (c) c))))
            (ok (typep c 'aj:set-locked) "held elsewhere past *lock-wait*")
            (ok (equal (getf (aj:set-locked-holder c) :host) "elsewhere") "says who holds it"))
          (ok (eq (handler-bind ((aj:set-locked
                                   (lambda (c) (declare (ignore c)) (invoke-restart 'aj:break-lock))))
                    (aj:with-set-lock (dir) :ran))
                  :ran)
              "BREAK-LOCK takes it"))
        (write-lock dir)
        (let ((aj:*stale-lock-age* 0))
          (ok (eq (aj:with-set-lock (dir) :ran) :ran) "a stale lock is removed"))
        (write-lock dir)
        (aj::%release-lock path "my-token")
        (ok (uiop:probe-file* path) "release leaves another image's lock alone")
        (delete-file path)))))

#+sb-thread
(deftest set-lock-waits
  (with-fresh-directory (dir "wait")
    (let* ((aj:*verbose* nil)
           (taken nil)
           (holder (sb-thread:make-thread
                    (lambda ()
                      (let ((aj:*verbose* nil))
                        (aj:with-set-lock (dir)
                          (setf taken t)
                          (sleep 1))))))
           (start (get-internal-real-time)))
      (loop until taken do (sleep 0.05))
      (let ((aj:*lock-wait* 30))
        (ok (eq (aj:with-set-lock (dir) :mine) :mine) "gets the lock once released"))
      (ok (> (- (get-internal-real-time) start) (* 0.5 internal-time-units-per-second))
          "waited for the holder")
      (sb-thread:join-thread holder))))

(deftest system-maven-dependencies
  (fixture-system)
  (let ((cs (aj:system-maven-dependencies "asdf-java-fixture")))
    (ok (plusp (length cs)))
    (ok (every (lambda (c) (typep c 'aj:maven-dependencies)) cs))))
