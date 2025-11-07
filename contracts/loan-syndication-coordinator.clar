;; title: loan-syndication-coordinator
;; version: 1.0.0
;; summary: Automates multi-bank loan syndication and payment settlement
;; description: Records loan participation percentages per bank, calculates pro-rata
;;              interest and principal allocations, automates payment distribution,
;;              and manages amendments with multi-party approval

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-params (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-invalid-percentage (err u105))
(define-constant err-loan-not-active (err u106))
(define-constant err-amendment-exists (err u107))
(define-constant err-already-approved (err u108))

;; Percentage is in basis points (10000 = 100%)
(define-constant percentage-basis u10000)

;; data vars
(define-data-var loan-id-nonce uint u0)
(define-data-var participant-id-nonce uint u0)
(define-data-var payment-id-nonce uint u0)
(define-data-var amendment-id-nonce uint u0)

;; data maps
(define-map loans
  uint
  {
    loan-name: (string-ascii 256),
    agent-bank: principal,
    principal-amount: uint,
    interest-rate-bps: uint,
    maturity-date: uint,
    is-active: bool,
    total-participants: uint,
    total-participation-pct: uint
  }
)

(define-map loan-participants
  uint
  {
    loan-id: uint,
    bank-address: principal,
    participation-pct: uint,
    total-payments-received: uint,
    join-block: uint
  }
)

(define-map payments
  uint
  {
    loan-id: uint,
    payment-type: (string-ascii 32),
    total-amount: uint,
    payment-block: uint,
    initiator: principal
  }
)

(define-map amendments
  uint
  {
    loan-id: uint,
    description: (string-ascii 512),
    documentation-hash: (string-ascii 64),
    proposer: principal,
    proposal-block: uint,
    approvals-count: uint,
    is-executed: bool
  }
)

(define-map loan-participant-ids
  uint
  (list 100 uint)
)

(define-map loan-payment-ids
  uint
  (list 500 uint)
)

(define-map loan-amendment-ids
  uint
  (list 50 uint)
)

(define-map amendment-approvals
  { amendment-id: uint, bank: principal }
  bool
)

;; Loan management
(define-public (register-loan
  (loan-name (string-ascii 256))
  (principal-amount uint)
  (interest-rate-bps uint)
  (maturity-date uint)
  )
  (let
    (
      (new-id (+ (var-get loan-id-nonce) u1))
    )
    (asserts! (> (len loan-name) u0) err-invalid-params)
    (asserts! (> principal-amount u0) err-invalid-params)
    (asserts! (> interest-rate-bps u0) err-invalid-params)
    (asserts! (> maturity-date stacks-block-height) err-invalid-params)
    
    (map-set loans new-id {
      loan-name: loan-name,
      agent-bank: tx-sender,
      principal-amount: principal-amount,
      interest-rate-bps: interest-rate-bps,
      maturity-date: maturity-date,
      is-active: true,
      total-participants: u0,
      total-participation-pct: u0
    })
    
    (map-set loan-participant-ids new-id (list))
    (map-set loan-payment-ids new-id (list))
    (map-set loan-amendment-ids new-id (list))
    
    (var-set loan-id-nonce new-id)
    (ok new-id)
  )
)

;; Add participating bank
(define-public (add-participant
  (loan-id uint)
  (bank-address principal)
  (participation-pct uint)
  )
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (new-participant-id (+ (var-get participant-id-nonce) u1))
      (current-participants (default-to (list) (map-get? loan-participant-ids loan-id)))
      (new-total-pct (+ (get total-participation-pct loan) participation-pct))
    )
    (asserts! (is-eq tx-sender (get agent-bank loan)) err-unauthorized)
    (asserts! (get is-active loan) err-loan-not-active)
    (asserts! (> participation-pct u0) err-invalid-params)
    (asserts! (<= new-total-pct percentage-basis) err-invalid-percentage)
    
    (map-set loan-participants new-participant-id {
      loan-id: loan-id,
      bank-address: bank-address,
      participation-pct: participation-pct,
      total-payments-received: u0,
      join-block: stacks-block-height
    })
    
    (map-set loans loan-id
      (merge loan {
        total-participants: (+ (get total-participants loan) u1),
        total-participation-pct: new-total-pct
      })
    )
    
    (map-set loan-participant-ids loan-id
      (unwrap! (as-max-len? (append current-participants new-participant-id) u100) err-invalid-params)
    )
    
    (var-set participant-id-nonce new-participant-id)
    (ok new-participant-id)
  )
)

;; Distribute interest payment pro-rata
(define-public (distribute-interest-payment
  (loan-id uint)
  (total-amount uint)
  )
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (new-payment-id (+ (var-get payment-id-nonce) u1))
      (current-payments (default-to (list) (map-get? loan-payment-ids loan-id)))
    )
    (asserts! (is-eq tx-sender (get agent-bank loan)) err-unauthorized)
    (asserts! (get is-active loan) err-loan-not-active)
    (asserts! (> total-amount u0) err-invalid-params)
    (asserts! (is-eq (get total-participation-pct loan) percentage-basis) err-invalid-percentage)
    
    (map-set payments new-payment-id {
      loan-id: loan-id,
      payment-type: "interest",
      total-amount: total-amount,
      payment-block: stacks-block-height,
      initiator: tx-sender
    })
    
    (map-set loan-payment-ids loan-id
      (unwrap! (as-max-len? (append current-payments new-payment-id) u500) err-invalid-params)
    )
    
    (var-set payment-id-nonce new-payment-id)
    (ok new-payment-id)
  )
)

;; Distribute principal payment pro-rata
(define-public (distribute-principal-payment
  (loan-id uint)
  (total-amount uint)
  )
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (new-payment-id (+ (var-get payment-id-nonce) u1))
      (current-payments (default-to (list) (map-get? loan-payment-ids loan-id)))
    )
    (asserts! (is-eq tx-sender (get agent-bank loan)) err-unauthorized)
    (asserts! (get is-active loan) err-loan-not-active)
    (asserts! (> total-amount u0) err-invalid-params)
    (asserts! (<= total-amount (get principal-amount loan)) err-invalid-params)
    
    (map-set payments new-payment-id {
      loan-id: loan-id,
      payment-type: "principal",
      total-amount: total-amount,
      payment-block: stacks-block-height,
      initiator: tx-sender
    })
    
    (map-set loan-payment-ids loan-id
      (unwrap! (as-max-len? (append current-payments new-payment-id) u500) err-invalid-params)
    )
    
    (var-set payment-id-nonce new-payment-id)
    (ok new-payment-id)
  )
)

;; Propose loan amendment
(define-public (propose-amendment
  (loan-id uint)
  (description (string-ascii 512))
  (documentation-hash (string-ascii 64))
  )
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (new-amendment-id (+ (var-get amendment-id-nonce) u1))
      (current-amendments (default-to (list) (map-get? loan-amendment-ids loan-id)))
    )
    (asserts! (is-eq tx-sender (get agent-bank loan)) err-unauthorized)
    (asserts! (get is-active loan) err-loan-not-active)
    (asserts! (> (len description) u0) err-invalid-params)
    
    (map-set amendments new-amendment-id {
      loan-id: loan-id,
      description: description,
      documentation-hash: documentation-hash,
      proposer: tx-sender,
      proposal-block: stacks-block-height,
      approvals-count: u0,
      is-executed: false
    })
    
    (map-set loan-amendment-ids loan-id
      (unwrap! (as-max-len? (append current-amendments new-amendment-id) u50) err-invalid-params)
    )
    
    (var-set amendment-id-nonce new-amendment-id)
    (ok new-amendment-id)
  )
)

;; Approve amendment
(define-public (approve-amendment
  (amendment-id uint)
  (participant-id uint)
  )
  (let
    (
      (amendment (unwrap! (map-get? amendments amendment-id) err-not-found))
      (participant (unwrap! (map-get? loan-participants participant-id) err-not-found))
      (already-approved (default-to false (map-get? amendment-approvals { amendment-id: amendment-id, bank: tx-sender })))
    )
    (asserts! (is-eq (get loan-id amendment) (get loan-id participant)) err-invalid-params)
    (asserts! (is-eq tx-sender (get bank-address participant)) err-unauthorized)
    (asserts! (not (get is-executed amendment)) err-invalid-params)
    (asserts! (not already-approved) err-already-approved)
    
    (map-set amendment-approvals
      { amendment-id: amendment-id, bank: tx-sender }
      true
    )
    
    (map-set amendments amendment-id
      (merge amendment {
        approvals-count: (+ (get approvals-count amendment) u1)
      })
    )
    
    (ok true)
  )
)

;; Deactivate loan
(define-public (deactivate-loan (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get agent-bank loan))) err-unauthorized)
    (map-set loans loan-id (merge loan { is-active: false }))
    (ok true)
  )
)

;; read only functions
(define-read-only (get-loan (loan-id uint))
  (ok (map-get? loans loan-id))
)

(define-read-only (get-participant (participant-id uint))
  (ok (map-get? loan-participants participant-id))
)

(define-read-only (get-payment (payment-id uint))
  (ok (map-get? payments payment-id))
)

(define-read-only (get-amendment (amendment-id uint))
  (ok (map-get? amendments amendment-id))
)

(define-read-only (get-loan-participant-ids (loan-id uint))
  (ok (map-get? loan-participant-ids loan-id))
)

(define-read-only (get-loan-payment-ids (loan-id uint))
  (ok (map-get? loan-payment-ids loan-id))
)

(define-read-only (get-loan-amendment-ids (loan-id uint))
  (ok (map-get? loan-amendment-ids loan-id))
)

(define-read-only (get-total-loans)
  (ok (var-get loan-id-nonce))
)

(define-read-only (has-approved-amendment (amendment-id uint) (bank principal))
  (ok (default-to false (map-get? amendment-approvals { amendment-id: amendment-id, bank: bank })))
)

(define-read-only (calculate-pro-rata-share (total-amount uint) (participation-pct uint))
  (ok (/ (* total-amount participation-pct) percentage-basis))
)

(define-read-only (get-participant-allocation
  (participant-id uint)
  (payment-amount uint)
  )
  (let
    (
      (participant (unwrap! (map-get? loan-participants participant-id) err-not-found))
    )
    (ok (/ (* payment-amount (get participation-pct participant)) percentage-basis))
  )
)

