
;; title: performance-hash-generator
;; version: 1.0.0
;; summary: Cryptographic system for creating unique digital fingerprints of musical performances
;; description: This contract ensures authenticity and prevents performance fraud through blockchain verification

;; traits
;; None required for this implementation

;; token definitions
;; No tokens defined in this contract

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_PERFORMANCE_EXISTS (err u101))
(define-constant ERR_PERFORMANCE_NOT_FOUND (err u102))
(define-constant ERR_INVALID_TIMESTAMP (err u103))
(define-constant ERR_INVALID_DURATION (err u104))
(define-constant ERR_VERIFICATION_FAILED (err u105))
(define-constant MAX_PERFORMANCE_DURATION u14400) ;; 4 hours in seconds
(define-constant MIN_PERFORMANCE_DURATION u30) ;; 30 seconds minimum
(define-constant MAX_METADATA_LENGTH u256)

;; data vars
(define-data-var performance-counter uint u0)
(define-data-var contract-paused bool false)
(define-data-var verification-threshold uint u3)

;; data maps
(define-map performances
  { performance-id: uint }
  {
    performer: principal,
    performance-hash: (buff 32),
    timestamp: uint,
    duration: uint,
    metadata: (string-ascii 256),
    verified: bool,
    verification-count: uint,
    creation-block: uint
  }
)

(define-map performance-by-hash
  { hash: (buff 32) }
  { performance-id: uint }
)

(define-map performer-performances
  { performer: principal, index: uint }
  { performance-id: uint }
)

(define-map performer-stats
  { performer: principal }
  {
    total-performances: uint,
    verified-performances: uint,
    total-duration: uint,
    first-performance-block: uint,
    reputation-score: uint
  }
)

(define-map verifiers
  { verifier: principal }
  { authorized: bool, verification-count: uint }
)

(define-map performance-verifications
  { performance-id: uint, verifier: principal }
  { verified: bool, verification-timestamp: uint }
)

;; public functions

;; Register a new musical performance with cryptographic hash
(define-public (register-performance (performance-hash (buff 32)) (duration uint) (metadata (string-ascii 256)))
  (let (
    (performance-id (+ (var-get performance-counter) u1))
    (current-block stacks-block-height)
  )
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (and (>= duration MIN_PERFORMANCE_DURATION) (<= duration MAX_PERFORMANCE_DURATION)) ERR_INVALID_DURATION)
    (asserts! (<= (len metadata) MAX_METADATA_LENGTH) ERR_INVALID_TIMESTAMP)
    (asserts! (is-none (map-get? performance-by-hash { hash: performance-hash })) ERR_PERFORMANCE_EXISTS)
    
    ;; Store performance data
    (map-set performances
      { performance-id: performance-id }
      {
        performer: tx-sender,
        performance-hash: performance-hash,
        timestamp: current-block,
        duration: duration,
        metadata: metadata,
        verified: false,
        verification-count: u0,
        creation-block: current-block
      }
    )
    
    ;; Create hash-to-id mapping
    (map-set performance-by-hash
      { hash: performance-hash }
      { performance-id: performance-id }
    )
    
    ;; Update performer stats
    (let (
      (current-stats (default-to 
        { total-performances: u0, verified-performances: u0, total-duration: u0, 
          first-performance-block: current-block, reputation-score: u0 }
        (map-get? performer-stats { performer: tx-sender })
      ))
    )
      (map-set performer-stats
        { performer: tx-sender }
        {
          total-performances: (+ (get total-performances current-stats) u1),
          verified-performances: (get verified-performances current-stats),
          total-duration: (+ (get total-duration current-stats) duration),
          first-performance-block: (if (is-eq (get total-performances current-stats) u0) 
                                     current-block 
                                     (get first-performance-block current-stats)),
          reputation-score: (calculate-reputation-score tx-sender)
        }
      )
    )
    
    ;; Store performer-performance mapping
    (let (
      (performer-performance-count (get total-performances 
        (default-to { total-performances: u0, verified-performances: u0, total-duration: u0, 
                     first-performance-block: u0, reputation-score: u0 }
                   (map-get? performer-stats { performer: tx-sender }))))
    )
      (map-set performer-performances
        { performer: tx-sender, index: performer-performance-count }
        { performance-id: performance-id }
      )
    )
    
    ;; Update counter
    (var-set performance-counter performance-id)
    
    (ok performance-id)
  )
)

;; Verify a performance (only authorized verifiers)
(define-public (verify-performance (performance-id uint))
  (let (
    (performance (unwrap! (map-get? performances { performance-id: performance-id }) ERR_PERFORMANCE_NOT_FOUND))
    (verifier-data (map-get? verifiers { verifier: tx-sender }))
    (current-block stacks-block-height)
  )
    (asserts! (not (var-get contract-paused)) ERR_NOT_AUTHORIZED)
    (asserts! (get authorized (default-to { authorized: false, verification-count: u0 } verifier-data)) ERR_NOT_AUTHORIZED)
    (asserts! (is-none (map-get? performance-verifications { performance-id: performance-id, verifier: tx-sender })) ERR_VERIFICATION_FAILED)
    
    ;; Record verification
    (map-set performance-verifications
      { performance-id: performance-id, verifier: tx-sender }
      { verified: true, verification-timestamp: current-block }
    )
    
    ;; Update verifier stats
    (map-set verifiers
      { verifier: tx-sender }
      {
        authorized: true,
        verification-count: (+ (get verification-count (default-to { authorized: false, verification-count: u0 } verifier-data)) u1)
      }
    )
    
    ;; Update performance verification count
    (let (
      (new-verification-count (+ (get verification-count performance) u1))
      (is-verified (>= new-verification-count (var-get verification-threshold)))
    )
      (map-set performances
        { performance-id: performance-id }
        (merge performance {
          verification-count: new-verification-count,
          verified: is-verified
        })
      )
      
      ;; Update performer stats if newly verified
      (if (and is-verified (not (get verified performance)))
        (let (
          (performer-stats-data (unwrap-panic (map-get? performer-stats { performer: (get performer performance) })))
        )
          (map-set performer-stats
            { performer: (get performer performance) }
            (merge performer-stats-data {
              verified-performances: (+ (get verified-performances performer-stats-data) u1),
              reputation-score: (calculate-reputation-score (get performer performance))
            })
          )
        )
        true
      )
    )
    
    (ok true)
  )
)

;; Authorize a verifier (only contract owner)
(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (map-set verifiers
      { verifier: verifier }
      { authorized: true, verification-count: u0 }
    )
    (ok true)
  )
)

;; Pause/unpause contract (only contract owner)
(define-public (set-contract-pause (paused bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-paused paused)
    (ok true)
  )
)

;; read only functions

;; Get performance details by ID
(define-read-only (get-performance (performance-id uint))
  (map-get? performances { performance-id: performance-id })
)

;; Get performance ID by hash
(define-read-only (get-performance-by-hash (performance-hash (buff 32)))
  (map-get? performance-by-hash { hash: performance-hash })
)

;; Get performer statistics
(define-read-only (get-performer-stats (performer principal))
  (map-get? performer-stats { performer: performer })
)

;; Check if performance is verified
(define-read-only (is-performance-verified (performance-id uint))
  (match (map-get? performances { performance-id: performance-id })
    performance (get verified performance)
    false
  )
)

;; Get current performance counter
(define-read-only (get-performance-counter)
  (var-get performance-counter)
)

;; Check if verifier is authorized
(define-read-only (is-authorized-verifier (verifier principal))
  (get authorized (default-to { authorized: false, verification-count: u0 } 
                  (map-get? verifiers { verifier: verifier })))
)

;; Get verification threshold
(define-read-only (get-verification-threshold)
  (var-get verification-threshold)
)

;; Check if contract is paused
(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

;; Get performance verification details
(define-read-only (get-performance-verification (performance-id uint) (verifier principal))
  (map-get? performance-verifications { performance-id: performance-id, verifier: verifier })
)

;; private functions

;; Calculate reputation score based on verified performances and duration
(define-private (calculate-reputation-score (performer principal))
  (let (
    (stats (default-to 
      { total-performances: u0, verified-performances: u0, total-duration: u0, 
        first-performance-block: u0, reputation-score: u0 }
      (map-get? performer-stats { performer: performer })))
  )
    (if (> (get total-performances stats) u0)
      (+ 
        (* (get verified-performances stats) u10) ;; 10 points per verified performance
        (/ (get total-duration stats) u60) ;; 1 point per minute of performance time
        (if (> (get verified-performances stats) u5) u50 u0) ;; Bonus for 5+ verified performances
      )
      u0
    )
  )
)
