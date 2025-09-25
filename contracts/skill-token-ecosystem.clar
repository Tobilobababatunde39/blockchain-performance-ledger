
;; title: skill-token-ecosystem
;; version: 1.0.0
;; summary: Blockchain-based reward system for musical achievements and practice milestones
;; description: Awards cryptocurrency tokens for practice milestones, competition victories, and technical achievements

;; traits
;; No external traits required

;; token definitions
(define-fungible-token skill-token)

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u200))
(define-constant ERR_INSUFFICIENT_BALANCE (err u201))
(define-constant ERR_ACHIEVEMENT_NOT_FOUND (err u202))
(define-constant ERR_ACHIEVEMENT_ALREADY_CLAIMED (err u203))
(define-constant ERR_MILESTONE_NOT_REACHED (err u204))
(define-constant ERR_INVALID_COMPETITION_RESULT (err u205))
(define-constant ERR_TRANSFER_FAILED (err u206))
(define-constant ERR_MINT_FAILED (err u207))
(define-constant TOKEN_DECIMALS u6)
(define-constant PRACTICE_HOUR_REWARD u1000000) ;; 1 token per hour
(define-constant COMPETITION_WIN_REWARD u5000000) ;; 5 tokens per win
(define-constant SKILL_MILESTONE_REWARD u2000000) ;; 2 tokens per milestone
(define-constant VERIFICATION_REWARD u500000) ;; 0.5 tokens per verification
(define-constant MAX_DAILY_PRACTICE_TOKENS u10000000) ;; 10 tokens max per day

;; data vars
(define-data-var token-minter principal CONTRACT_OWNER)
(define-data-var total-achievements uint u0)
(define-data-var contract-active bool true)
(define-data-var daily-mint-limit uint u100000000) ;; 100 tokens per day limit

;; data maps
(define-map achievements
  { achievement-id: uint }
  {
    achiever: principal,
    achievement-type: (string-ascii 64),
    description: (string-ascii 256),
    token-reward: uint,
    timestamp: uint,
    claimed: bool,
    verification-required: bool,
    verifier: (optional principal)
  }
)

(define-map practice-sessions
  { user: principal, session-date: uint }
  {
    total-minutes: uint,
    sessions-count: uint,
    tokens-earned: uint,
    last-session-timestamp: uint
  }
)

(define-map competition-results
  { competition-id: uint, participant: principal }
  {
    position: uint,
    total-participants: uint,
    competition-name: (string-ascii 128),
    timestamp: uint,
    verified: bool,
    tokens-awarded: uint
  }
)

(define-map skill-milestones
  { user: principal }
  {
    current-level: uint,
    total-practice-hours: uint,
    achievements-unlocked: uint,
    milestone-tokens-earned: uint,
    last-milestone-timestamp: uint
  }
)

(define-map user-balances
  { user: principal }
  {
    available-balance: uint,
    locked-balance: uint,
    total-earned: uint,
    last-activity: uint
  }
)

(define-map daily-minting
  { date: uint }
  { total-minted: uint, mint-count: uint }
)

(define-map authorized-verifiers
  { verifier: principal }
  { authorized: bool, verifications-performed: uint }
)

;; public functions

;; Record practice session and mint rewards
(define-public (record-practice-session (minutes uint) (session-description (string-ascii 256)))
  (let (
    (current-block stacks-block-height)
    (today (/ current-block u1000)) ;; Approximate day from block
    (tokens-to-mint (calculate-practice-tokens minutes))
    (current-session (default-to 
      { total-minutes: u0, sessions-count: u0, tokens-earned: u0, last-session-timestamp: u0 }
      (map-get? practice-sessions { user: tx-sender, session-date: today })
    ))
  )
    (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
    (asserts! (> minutes u0) ERR_MILESTONE_NOT_REACHED)
    (asserts! (<= (+ (get tokens-earned current-session) tokens-to-mint) MAX_DAILY_PRACTICE_TOKENS) ERR_INSUFFICIENT_BALANCE)
    
    ;; Update practice session data
    (map-set practice-sessions
      { user: tx-sender, session-date: today }
      {
        total-minutes: (+ (get total-minutes current-session) minutes),
        sessions-count: (+ (get sessions-count current-session) u1),
        tokens-earned: (+ (get tokens-earned current-session) tokens-to-mint),
        last-session-timestamp: current-block
      }
    )
    
    ;; Update skill milestones
    (unwrap! (update-skill-milestones tx-sender minutes) ERR_MINT_FAILED)
    
    ;; Mint tokens
    (try! (ft-mint? skill-token tokens-to-mint tx-sender))
    
    ;; Update user balance tracking
    (unwrap! (update-user-balance tx-sender tokens-to-mint "practice") ERR_MINT_FAILED)
    
    ;; Track daily minting
    (unwrap! (track-daily-mint tokens-to-mint today) ERR_MINT_FAILED)
    
    (ok tokens-to-mint)
  )
)

;; Submit competition result for verification
(define-public (submit-competition-result (competition-name (string-ascii 128)) (position uint) (total-participants uint))
  (let (
    (achievement-id (+ (var-get total-achievements) u1))
    (current-block stacks-block-height)
    (token-reward (calculate-competition-tokens position total-participants))
  )
    (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
    (asserts! (and (> position u0) (<= position total-participants)) ERR_INVALID_COMPETITION_RESULT)
    (asserts! (> total-participants u1) ERR_INVALID_COMPETITION_RESULT)
    
    ;; Create achievement record
    (map-set achievements
      { achievement-id: achievement-id }
      {
        achiever: tx-sender,
        achievement-type: "competition",
        description: competition-name,
        token-reward: token-reward,
        timestamp: current-block,
        claimed: false,
        verification-required: true,
        verifier: none
      }
    )
    
    ;; Store competition result
    (map-set competition-results
      { competition-id: achievement-id, participant: tx-sender }
      {
        position: position,
        total-participants: total-participants,
        competition-name: competition-name,
        timestamp: current-block,
        verified: false,
        tokens-awarded: u0
      }
    )
    
    (var-set total-achievements achievement-id)
    (ok achievement-id)
  )
)

;; Verify and approve competition result (authorized verifiers only)
(define-public (verify-competition-result (achievement-id uint))
  (let (
    (achievement (unwrap! (map-get? achievements { achievement-id: achievement-id }) ERR_ACHIEVEMENT_NOT_FOUND))
    (verifier-auth (get authorized (default-to { authorized: false, verifications-performed: u0 }
                   (map-get? authorized-verifiers { verifier: tx-sender }))))
  )
    (asserts! verifier-auth ERR_NOT_AUTHORIZED)
    (asserts! (get verification-required achievement) ERR_ACHIEVEMENT_ALREADY_CLAIMED)
    (asserts! (not (get claimed achievement)) ERR_ACHIEVEMENT_ALREADY_CLAIMED)
    
    ;; Update achievement with verifier info
    (map-set achievements
      { achievement-id: achievement-id }
      (merge achievement {
        verifier: (some tx-sender),
        claimed: false ;; Still needs to be claimed by user
      })
    )
    
    ;; Update verifier stats
    (let (
      (verifier-data (default-to { authorized: true, verifications-performed: u0 }
                     (map-get? authorized-verifiers { verifier: tx-sender })))
    )
      (map-set authorized-verifiers
        { verifier: tx-sender }
        {
          authorized: true,
          verifications-performed: (+ (get verifications-performed verifier-data) u1)
        }
      )
    )
    
    ;; Award verification tokens to verifier
    (try! (ft-mint? skill-token VERIFICATION_REWARD tx-sender))
    (unwrap! (update-user-balance tx-sender VERIFICATION_REWARD "verification") ERR_MINT_FAILED)
    
    (ok true)
  )
)

;; Claim verified achievement tokens
(define-public (claim-achievement-tokens (achievement-id uint))
  (let (
    (achievement (unwrap! (map-get? achievements { achievement-id: achievement-id }) ERR_ACHIEVEMENT_NOT_FOUND))
  )
    (asserts! (is-eq (get achiever achievement) tx-sender) ERR_NOT_AUTHORIZED)
    (asserts! (not (get claimed achievement)) ERR_ACHIEVEMENT_ALREADY_CLAIMED)
    (asserts! (or (not (get verification-required achievement)) 
                  (is-some (get verifier achievement))) ERR_MILESTONE_NOT_REACHED)
    
    ;; Mark as claimed
    (map-set achievements
      { achievement-id: achievement-id }
      (merge achievement { claimed: true })
    )
    
    ;; Mint tokens
    (try! (ft-mint? skill-token (get token-reward achievement) tx-sender))
    (unwrap! (update-user-balance tx-sender (get token-reward achievement) "achievement") ERR_MINT_FAILED)
    
    (ok (get token-reward achievement))
  )
)

;; Transfer tokens between users
(define-public (transfer-tokens (amount uint) (recipient principal))
  (begin
    (asserts! (var-get contract-active) ERR_NOT_AUTHORIZED)
    (try! (ft-transfer? skill-token amount tx-sender recipient))
    (ok true)
  )
)

;; Authorize verifier (contract owner only)
(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (map-set authorized-verifiers
      { verifier: verifier }
      { authorized: true, verifications-performed: u0 }
    )
    (ok true)
  )
)

;; Set contract active status (contract owner only)
(define-public (set-contract-active (active bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_NOT_AUTHORIZED)
    (var-set contract-active active)
    (ok true)
  )
)

;; read only functions

;; Get token balance for user
(define-read-only (get-balance (user principal))
  (ft-get-balance skill-token user)
)

;; Get achievement details
(define-read-only (get-achievement (achievement-id uint))
  (map-get? achievements { achievement-id: achievement-id })
)

;; Get practice session data
(define-read-only (get-practice-session (user principal) (date uint))
  (map-get? practice-sessions { user: user, session-date: date })
)

;; Get skill milestones for user
(define-read-only (get-skill-milestones (user principal))
  (map-get? skill-milestones { user: user })
)

;; Get competition result
(define-read-only (get-competition-result (competition-id uint) (participant principal))
  (map-get? competition-results { competition-id: competition-id, participant: participant })
)

;; Check if user is authorized verifier
(define-read-only (is-authorized-verifier (user principal))
  (get authorized (default-to { authorized: false, verifications-performed: u0 }
                  (map-get? authorized-verifiers { verifier: user })))
)

;; Get total supply of tokens
(define-read-only (get-total-supply)
  (ft-get-supply skill-token)
)

;; Get current achievement counter
(define-read-only (get-total-achievements)
  (var-get total-achievements)
)

;; Check if contract is active
(define-read-only (is-contract-active)
  (var-get contract-active)
)

;; Get user balance details
(define-read-only (get-user-balance-details (user principal))
  (map-get? user-balances { user: user })
)

;; private functions

;; Calculate tokens for practice session
(define-private (calculate-practice-tokens (minutes uint))
  (/ (* minutes PRACTICE_HOUR_REWARD) u60) ;; Convert minutes to tokens
)

;; Calculate tokens for competition result
(define-private (calculate-competition-tokens (position uint) (total-participants uint))
  (let (
    (percentage-rank (/ (* u100 (- total-participants position)) total-participants))
  )
    (if (is-eq position u1)
      COMPETITION_WIN_REWARD ;; Winner gets full reward
      (if (<= position u3)
        (/ (* COMPETITION_WIN_REWARD u75) u100) ;; Top 3 get 75%
        (if (<= percentage-rank u25)
          (/ (* COMPETITION_WIN_REWARD u50) u100) ;; Top 25% get 50%
          (/ (* COMPETITION_WIN_REWARD u25) u100) ;; Others get 25%
        )
      )
    )
  )
)

;; Update skill milestones for user
(define-private (update-skill-milestones (user principal) (practice-minutes uint))
  (let (
    (current-milestones (default-to 
      { current-level: u0, total-practice-hours: u0, achievements-unlocked: u0, 
        milestone-tokens-earned: u0, last-milestone-timestamp: u0 }
      (map-get? skill-milestones { user: user })
    ))
    (new-total-hours (+ (get total-practice-hours current-milestones) (/ practice-minutes u60)))
    (new-level (calculate-skill-level new-total-hours))
    (level-up (> new-level (get current-level current-milestones)))
  )
    (map-set skill-milestones
      { user: user }
      {
        current-level: new-level,
        total-practice-hours: new-total-hours,
        achievements-unlocked: (if level-up 
                               (+ (get achievements-unlocked current-milestones) u1)
                               (get achievements-unlocked current-milestones)),
        milestone-tokens-earned: (if level-up
                                 (+ (get milestone-tokens-earned current-milestones) SKILL_MILESTONE_REWARD)
                                 (get milestone-tokens-earned current-milestones)),
        last-milestone-timestamp: (if level-up 
                                  stacks-block-height
                                  (get last-milestone-timestamp current-milestones))
      }
    )
    
    ;; Mint milestone tokens if level up
    (if level-up
      (begin
        (try! (ft-mint? skill-token SKILL_MILESTONE_REWARD user))
        (ok true)
      )
      (ok true)
    )
  )
)

;; Calculate skill level based on practice hours
(define-private (calculate-skill-level (total-hours uint))
  (if (>= total-hours u1000) u10 ;; Master level
    (if (>= total-hours u500) u9
      (if (>= total-hours u250) u8
        (if (>= total-hours u125) u7
          (if (>= total-hours u75) u6
            (if (>= total-hours u50) u5
              (if (>= total-hours u25) u4
                (if (>= total-hours u10) u3
                  (if (>= total-hours u5) u2
                    (if (>= total-hours u1) u1 u0)
                  )
                )
              )
            )
          )
        )
      )
    )
  )
)

;; Update user balance tracking
(define-private (update-user-balance (user principal) (amount uint) (source (string-ascii 32)))
  (let (
    (current-balance (default-to 
      { available-balance: u0, locked-balance: u0, total-earned: u0, last-activity: u0 }
      (map-get? user-balances { user: user })
    ))
    (current-block stacks-block-height)
  )
    (map-set user-balances
      { user: user }
      {
        available-balance: (+ (get available-balance current-balance) amount),
        locked-balance: (get locked-balance current-balance),
        total-earned: (+ (get total-earned current-balance) amount),
        last-activity: current-block
      }
    )
    (ok true)
  )
)

;; Track daily minting limits
(define-private (track-daily-mint (amount uint) (date uint))
  (let (
    (daily-data (default-to { total-minted: u0, mint-count: u0 }
                (map-get? daily-minting { date: date })))
  )
    (map-set daily-minting
      { date: date }
      {
        total-minted: (+ (get total-minted daily-data) amount),
        mint-count: (+ (get mint-count daily-data) u1)
      }
    )
    (ok true)
  )
)
