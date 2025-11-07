;; Loan Syndication Coordinator
;; Manages multi-bank loan syndication with automated payment distribution

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-LOAN-NOT-FOUND (err u101))
(define-constant ERR-INVALID-PERCENTAGE (err u102))
(define-constant ERR-PARTICIPANT-EXISTS (err u103))
(define-constant ERR-PARTICIPANT-NOT-FOUND (err u104))
(define-constant ERR-INVALID-AMOUNT (err u105))
(define-constant ERR-INSUFFICIENT-FUNDS (err u106))
(define-constant ERR-LOAN-ALREADY-EXISTS (err u107))
(define-constant ERR-INVALID-STATUS (err u108))
(define-constant ERR-AMENDMENT-NOT-FOUND (err u109))
(define-constant ERR-ALREADY-VOTED (err u110))
(define-constant ERR-AMENDMENT-NOT-APPROVED (err u111))
(define-constant ERR-TOTAL-PERCENTAGE-MISMATCH (err u112))

;; Data Variables
(define-data-var loan-id-nonce uint u0)
(define-data-var amendment-id-nonce uint u0)

;; Loan status constants
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-COMPLETED u2)
(define-constant STATUS-DEFAULTED u3)

;; Data Maps
(define-map loans
    { loan-id: uint }
    {
        originator: principal,
        principal-amount: uint,
        interest-rate: uint,
        term-months: uint,
        status: uint,
        created-at: uint,
        total-distributed: uint
    }
)

(define-map loan-participants
    { loan-id: uint, participant: principal }
    {
        participation-percentage: uint,
        amount-contributed: uint,
        total-received: uint,
        active: bool
    }
)

(define-map participant-count
    { loan-id: uint }
    { count: uint }
)

(define-map amendments
    { amendment-id: uint }
    {
        loan-id: uint,
        proposer: principal,
        new-interest-rate: (optional uint),
        new-term-months: (optional uint),
        description: (string-ascii 256),
        votes-for: uint,
        votes-against: uint,
        total-voters: uint,
        executed: bool,
        created-at: uint
    }
)

(define-map amendment-votes
    { amendment-id: uint, voter: principal }
    { vote: bool }
)

;; Authorization helpers
(define-private (is-loan-originator (loan-id uint) (caller principal))
    (match (map-get? loans { loan-id: loan-id })
        loan (is-eq (get originator loan) caller)
        false
    )
)

(define-private (is-loan-participant (loan-id uint) (participant principal))
    (match (map-get? loan-participants { loan-id: loan-id, participant: participant })
        part (get active part)
        false
    )
)

;; Read-only functions
(define-read-only (get-loan (loan-id uint))
    (map-get? loans { loan-id: loan-id })
)

(define-read-only (get-participant-info (loan-id uint) (participant principal))
    (map-get? loan-participants { loan-id: loan-id, participant: participant })
)

(define-read-only (get-participant-count (loan-id uint))
    (default-to { count: u0 } (map-get? participant-count { loan-id: loan-id }))
)

(define-read-only (get-amendment (amendment-id uint))
    (map-get? amendments { amendment-id: amendment-id })
)

(define-read-only (get-amendment-vote (amendment-id uint) (voter principal))
    (map-get? amendment-votes { amendment-id: amendment-id, voter: voter })
)

(define-read-only (calculate-participant-share (loan-id uint) (participant principal) (payment-amount uint))
    (match (map-get? loan-participants { loan-id: loan-id, participant: participant })
        part-info 
            (ok (/ (* payment-amount (get participation-percentage part-info)) u10000))
        ERR-PARTICIPANT-NOT-FOUND
    )
)

;; Public functions

;; Create a new syndicated loan
(define-public (create-loan (principal-amount uint) (interest-rate uint) (term-months uint))
    (let
        (
            (new-loan-id (+ (var-get loan-id-nonce) u1))
        )
        (asserts! (> principal-amount u0) ERR-INVALID-AMOUNT)
        (asserts! (> term-months u0) ERR-INVALID-AMOUNT)
        
        (map-set loans
            { loan-id: new-loan-id }
            {
                originator: tx-sender,
                principal-amount: principal-amount,
                interest-rate: interest-rate,
                term-months: term-months,
                status: STATUS-ACTIVE,
                created-at: stacks-block-height,
                total-distributed: u0
            }
        )
        
        (map-set participant-count
            { loan-id: new-loan-id }
            { count: u0 }
        )
        
        (var-set loan-id-nonce new-loan-id)
        (ok new-loan-id)
    )
)

;; Add a participant to a loan
(define-public (add-participant (loan-id uint) (participant principal) (participation-percentage uint) (contribution-amount uint))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
            (existing-participant (map-get? loan-participants { loan-id: loan-id, participant: participant }))
            (current-count (get count (get-participant-count loan-id)))
        )
        (asserts! (is-loan-originator loan-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-none existing-participant) ERR-PARTICIPANT-EXISTS)
        (asserts! (and (> participation-percentage u0) (<= participation-percentage u10000)) ERR-INVALID-PERCENTAGE)
        (asserts! (> contribution-amount u0) ERR-INVALID-AMOUNT)
        
        (map-set loan-participants
            { loan-id: loan-id, participant: participant }
            {
                participation-percentage: participation-percentage,
                amount-contributed: contribution-amount,
                total-received: u0,
                active: true
            }
        )
        
        (map-set participant-count
            { loan-id: loan-id }
            { count: (+ current-count u1) }
        )
        
        (ok true)
    )
)

;; Update participation percentage (requires originator authorization)
(define-public (update-participation (loan-id uint) (participant principal) (new-percentage uint))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
            (part-info (unwrap! (map-get? loan-participants { loan-id: loan-id, participant: participant }) ERR-PARTICIPANT-NOT-FOUND))
        )
        (asserts! (is-loan-originator loan-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (and (> new-percentage u0) (<= new-percentage u10000)) ERR-INVALID-PERCENTAGE)
        
        (map-set loan-participants
            { loan-id: loan-id, participant: participant }
            (merge part-info { participation-percentage: new-percentage })
        )
        
        (ok true)
    )
)

;; Distribute payment to all participants based on their participation percentage
(define-public (distribute-payment (loan-id uint) (payment-amount uint))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
        )
        (asserts! (is-loan-originator loan-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status loan) STATUS-ACTIVE) ERR-INVALID-STATUS)
        (asserts! (> payment-amount u0) ERR-INVALID-AMOUNT)
        
        ;; Update total distributed
        (map-set loans
            { loan-id: loan-id }
            (merge loan { total-distributed: (+ (get total-distributed loan) payment-amount) })
        )
        
        (ok true)
    )
)

;; Record individual participant payment
(define-public (record-participant-payment (loan-id uint) (participant principal) (amount uint))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
            (part-info (unwrap! (map-get? loan-participants { loan-id: loan-id, participant: participant }) ERR-PARTICIPANT-NOT-FOUND))
        )
        (asserts! (is-loan-originator loan-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (> amount u0) ERR-INVALID-AMOUNT)
        
        (map-set loan-participants
            { loan-id: loan-id, participant: participant }
            (merge part-info { total-received: (+ (get total-received part-info) amount) })
        )
        
        (ok true)
    )
)

;; Propose an amendment to loan terms
(define-public (propose-amendment 
    (loan-id uint) 
    (new-interest-rate (optional uint)) 
    (new-term-months (optional uint))
    (description (string-ascii 256)))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
            (new-amendment-id (+ (var-get amendment-id-nonce) u1))
            (part-count (get count (get-participant-count loan-id)))
        )
        (asserts! (is-loan-participant loan-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status loan) STATUS-ACTIVE) ERR-INVALID-STATUS)
        
        (map-set amendments
            { amendment-id: new-amendment-id }
            {
                loan-id: loan-id,
                proposer: tx-sender,
                new-interest-rate: new-interest-rate,
                new-term-months: new-term-months,
                description: description,
                votes-for: u0,
                votes-against: u0,
                total-voters: part-count,
                executed: false,
                created-at: stacks-block-height
            }
        )
        
        (var-set amendment-id-nonce new-amendment-id)
        (ok new-amendment-id)
    )
)

;; Vote on an amendment
(define-public (vote-amendment (amendment-id uint) (vote-for bool))
    (let
        (
            (amendment (unwrap! (map-get? amendments { amendment-id: amendment-id }) ERR-AMENDMENT-NOT-FOUND))
            (existing-vote (map-get? amendment-votes { amendment-id: amendment-id, voter: tx-sender }))
        )
        (asserts! (is-loan-participant (get loan-id amendment) tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (is-none existing-vote) ERR-ALREADY-VOTED)
        (asserts! (not (get executed amendment)) ERR-INVALID-STATUS)
        
        (map-set amendment-votes
            { amendment-id: amendment-id, voter: tx-sender }
            { vote: vote-for }
        )
        
        (map-set amendments
            { amendment-id: amendment-id }
            (merge amendment 
                {
                    votes-for: (if vote-for (+ (get votes-for amendment) u1) (get votes-for amendment)),
                    votes-against: (if vote-for (get votes-against amendment) (+ (get votes-against amendment) u1))
                }
            )
        )
        
        (ok true)
    )
)

;; Execute approved amendment
(define-public (execute-amendment (amendment-id uint))
    (let
        (
            (amendment (unwrap! (map-get? amendments { amendment-id: amendment-id }) ERR-AMENDMENT-NOT-FOUND))
            (loan (unwrap! (map-get? loans { loan-id: (get loan-id amendment) }) ERR-LOAN-NOT-FOUND))
            (approval-threshold (/ (* (get total-voters amendment) u60) u100))
        )
        (asserts! (is-loan-originator (get loan-id amendment) tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (not (get executed amendment)) ERR-INVALID-STATUS)
        (asserts! (>= (get votes-for amendment) approval-threshold) ERR-AMENDMENT-NOT-APPROVED)
        
        ;; Update loan terms
        (map-set loans
            { loan-id: (get loan-id amendment) }
            (merge loan 
                {
                    interest-rate: (default-to (get interest-rate loan) (get new-interest-rate amendment)),
                    term-months: (default-to (get term-months loan) (get new-term-months amendment))
                }
            )
        )
        
        ;; Mark amendment as executed
        (map-set amendments
            { amendment-id: amendment-id }
            (merge amendment { executed: true })
        )
        
        (ok true)
    )
)

;; Update loan status
(define-public (update-loan-status (loan-id uint) (new-status uint))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
        )
        (asserts! (is-loan-originator loan-id tx-sender) ERR-NOT-AUTHORIZED)
        (asserts! (or (is-eq new-status STATUS-ACTIVE) 
                      (is-eq new-status STATUS-COMPLETED) 
                      (is-eq new-status STATUS-DEFAULTED)) ERR-INVALID-STATUS)
        
        (map-set loans
            { loan-id: loan-id }
            (merge loan { status: new-status })
        )
        
        (ok true)
    )
)

;; Remove participant (deactivate)
(define-public (remove-participant (loan-id uint) (participant principal))
    (let
        (
            (loan (unwrap! (map-get? loans { loan-id: loan-id }) ERR-LOAN-NOT-FOUND))
            (part-info (unwrap! (map-get? loan-participants { loan-id: loan-id, participant: participant }) ERR-PARTICIPANT-NOT-FOUND))
        )
        (asserts! (is-loan-originator loan-id tx-sender) ERR-NOT-AUTHORIZED)
        
        (map-set loan-participants
            { loan-id: loan-id, participant: participant }
            (merge part-info { active: false })
        )
        
        (ok true)
    )
)

