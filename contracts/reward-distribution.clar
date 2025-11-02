;; Reward Distribution Contract
;; Rewards efficient water usage and penalties for overuse

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-unauthorized (err u301))
(define-constant err-invalid-amount (err u302))
(define-constant err-insufficient-pool (err u303))
(define-constant err-farmer-not-found (err u304))
(define-constant err-already-claimed (err u305))
(define-constant err-invalid-parameters (err u306))
(define-constant err-no-rewards (err u307))

;; Data Variables
(define-data-var reward-pool uint u0)
(define-data-var penalty-pool uint u0)
(define-data-var total-rewards-distributed uint u0)
(define-data-var total-penalties-collected uint u0)
(define-data-var efficiency-threshold uint u85) ;; 85% efficiency target
(define-data-var reward-multiplier uint u100) ;; Base multiplier 1.0x
(define-data-var penalty-multiplier uint u150) ;; Penalty multiplier 1.5x
(define-data-var next-cycle-id uint u1)

;; Data Maps
(define-map farmer-profiles
  principal
  {
    total-earned: uint,
    total-penalties: uint,
    efficiency-score: uint,
    active-cycles: uint,
    last-claim-cycle: uint
  }
)

(define-map usage-records
  { farmer: principal, cycle-id: uint }
  {
    planned-usage: uint,
    actual-usage: uint,
    efficiency-percentage: uint,
    timestamp: uint,
    verified: bool
  }
)

(define-map reward-claims
  { farmer: principal, cycle-id: uint }
  {
    reward-amount: uint,
    penalty-amount: uint,
    claimed: bool,
    claim-timestamp: uint
  }
)

(define-map cycle-stats
  { cycle-id: uint }
  {
    total-participants: uint,
    average-efficiency: uint,
    total-rewards-issued: uint,
    total-penalties-issued: uint,
    start-block: uint,
    end-block: uint,
    finalized: bool
  }
)

(define-map farmer-balances principal uint)

;; Usage Recording Functions
(define-public (record-usage (farmer principal) (cycle-id uint) (planned uint) (actual uint))
  (let
    (
      (efficiency (if (> planned u0)
        (/ (* (if (<= actual planned) actual planned) u100) planned)
        u0
      ))
      (profile (default-to 
        { total-earned: u0, total-penalties: u0, efficiency-score: u0, active-cycles: u0, last-claim-cycle: u0 }
        (map-get? farmer-profiles farmer)
      ))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> planned u0) err-invalid-amount)
    (asserts! (> actual u0) err-invalid-amount)
    
    (map-set usage-records
      { farmer: farmer, cycle-id: cycle-id }
      {
        planned-usage: planned,
        actual-usage: actual,
        efficiency-percentage: efficiency,
        timestamp: stacks-block-height,
        verified: true
      }
    )
    
    ;; Update farmer profile
    (map-set farmer-profiles farmer
      (merge profile {
        efficiency-score: (/ (+ (get efficiency-score profile) efficiency) u2),
        active-cycles: (+ (get active-cycles profile) u1)
      })
    )
    (ok efficiency)
  )
)

;; Reward Calculation and Distribution
(define-public (calculate-reward (farmer principal) (cycle-id uint))
  (let
    (
      (usage (unwrap! (map-get? usage-records { farmer: farmer, cycle-id: cycle-id }) err-farmer-not-found))
      (efficiency (get efficiency-percentage usage))
      (base-reward u1000)
      (reward-amount (if (>= efficiency (var-get efficiency-threshold))
        ;; Reward for meeting/exceeding threshold
        (/ (* base-reward (var-get reward-multiplier) (- efficiency u50)) u10000)
        u0
      ))
      (penalty-amount (if (< efficiency (var-get efficiency-threshold))
        ;; Penalty for falling short
        (/ (* base-reward (var-get penalty-multiplier) (- (var-get efficiency-threshold) efficiency)) u10000)
        u0
      ))
      (existing-claim (map-get? reward-claims { farmer: farmer, cycle-id: cycle-id }))
    )
    (asserts! (is-none existing-claim) err-already-claimed)
    (asserts! (get verified usage) err-unauthorized)
    
    ;; Create reward claim
    (map-set reward-claims
      { farmer: farmer, cycle-id: cycle-id }
      {
        reward-amount: reward-amount,
        penalty-amount: penalty-amount,
        claimed: false,
        claim-timestamp: u0
      }
    )
    (ok { reward: reward-amount, penalty: penalty-amount })
  )
)

(define-public (claim-rewards (cycle-id uint))
  (let
    (
      (claim-data (unwrap! (map-get? reward-claims { farmer: tx-sender, cycle-id: cycle-id }) err-no-rewards))
      (profile (unwrap! (map-get? farmer-profiles tx-sender) err-farmer-not-found))
      (current-balance (default-to u0 (map-get? farmer-balances tx-sender)))
      (reward-amt (get reward-amount claim-data))
      (penalty-amt (get penalty-amount claim-data))
    )
    (asserts! (not (get claimed claim-data)) err-already-claimed)
    (asserts! (>= (var-get reward-pool) reward-amt) err-insufficient-pool)
    
    ;; Process reward
    (if (> reward-amt u0)
      (begin
        (var-set reward-pool (- (var-get reward-pool) reward-amt))
        (map-set farmer-balances tx-sender (+ current-balance reward-amt))
        (var-set total-rewards-distributed (+ (var-get total-rewards-distributed) reward-amt))
      )
      true
    )
    
    ;; Process penalty
    (if (> penalty-amt u0)
      (begin
        (map-set farmer-balances tx-sender (if (>= current-balance penalty-amt)
          (- current-balance penalty-amt)
          u0
        ))
        (var-set penalty-pool (+ (var-get penalty-pool) penalty-amt))
        (var-set total-penalties-collected (+ (var-get total-penalties-collected) penalty-amt))
      )
      true
    )
    
    ;; Update claim status
    (map-set reward-claims
      { farmer: tx-sender, cycle-id: cycle-id }
      (merge claim-data { claimed: true, claim-timestamp: stacks-block-height })
    )
    
    ;; Update profile
    (map-set farmer-profiles tx-sender
      (merge profile {
        total-earned: (+ (get total-earned profile) reward-amt),
        total-penalties: (+ (get total-penalties profile) penalty-amt),
        last-claim-cycle: cycle-id
      })
    )
    (ok { reward: reward-amt, penalty: penalty-amt })
  )
)

;; Cycle Management
(define-public (start-cycle (start-block uint) (end-block uint))
  (let
    (
      (cycle-id (var-get next-cycle-id))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> end-block start-block) err-invalid-parameters)
    
    (map-set cycle-stats
      { cycle-id: cycle-id }
      {
        total-participants: u0,
        average-efficiency: u0,
        total-rewards-issued: u0,
        total-penalties-issued: u0,
        start-block: start-block,
        end-block: end-block,
        finalized: false
      }
    )
    (var-set next-cycle-id (+ cycle-id u1))
    (ok cycle-id)
  )
)

(define-public (finalize-cycle (cycle-id uint) (avg-efficiency uint))
  (let
    (
      (cycle-data (unwrap! (map-get? cycle-stats { cycle-id: cycle-id }) err-invalid-parameters))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get finalized cycle-data)) err-already-claimed)
    
    (ok (map-set cycle-stats
      { cycle-id: cycle-id }
      (merge cycle-data { 
        average-efficiency: avg-efficiency,
        finalized: true 
      })
    ))
  )
)

;; Pool Management
(define-public (fund-reward-pool (amount uint))
  (begin
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set reward-pool (+ (var-get reward-pool) amount))
    (ok (var-get reward-pool))
  )
)

(define-public (withdraw-from-penalty-pool (recipient principal) (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (>= (var-get penalty-pool) amount) err-insufficient-pool)
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    (var-set penalty-pool (- (var-get penalty-pool) amount))
    (ok (var-get penalty-pool))
  )
)

(define-public (withdraw-farmer-balance (amount uint))
  (let
    (
      (balance (default-to u0 (map-get? farmer-balances tx-sender)))
    )
    (asserts! (>= balance amount) err-insufficient-pool)
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    (map-set farmer-balances tx-sender (- balance amount))
    (ok (- balance amount))
  )
)

;; Query Functions
(define-read-only (get-farmer-profile (farmer principal))
  (map-get? farmer-profiles farmer)
)

(define-read-only (get-usage-record (farmer principal) (cycle-id uint))
  (map-get? usage-records { farmer: farmer, cycle-id: cycle-id })
)

(define-read-only (get-reward-claim (farmer principal) (cycle-id uint))
  (map-get? reward-claims { farmer: farmer, cycle-id: cycle-id })
)

(define-read-only (get-cycle-stats (cycle-id uint))
  (map-get? cycle-stats { cycle-id: cycle-id })
)

(define-read-only (get-farmer-balance (farmer principal))
  (default-to u0 (map-get? farmer-balances farmer))
)

(define-read-only (get-pool-balances)
  { 
    reward-pool: (var-get reward-pool),
    penalty-pool: (var-get penalty-pool),
    total-distributed: (var-get total-rewards-distributed),
    total-penalties: (var-get total-penalties-collected)
  }
)

;; Admin Functions
(define-public (set-efficiency-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold u100) err-invalid-parameters)
    (ok (var-set efficiency-threshold new-threshold))
  )
)

(define-public (set-reward-multiplier (new-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set reward-multiplier new-multiplier))
  )
)

(define-public (set-penalty-multiplier (new-multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set penalty-multiplier new-multiplier))
  )
)

;; title: reward-distribution
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

