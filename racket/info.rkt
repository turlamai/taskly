#lang info

(define collection 'multi)
;; Native Racket business core. The remaining Rivet dependency is limited
;; to the managed updater until the shared distribution migration is qualified.
(define deps '("base"
               "crypto-lib"
               "db-lib"
               "net-lib"
               "rivet"))
(define build-deps '("rackunit-lib"))
(define pkg-desc "Taskly shared Racket application core")
(define version "0.1.0")
(define pkg-authors '("turlamai"))
