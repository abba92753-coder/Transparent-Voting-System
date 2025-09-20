;; Secure Ballot Casting Contract
;; Anonymous yet verifiable voting system with cryptographic proof of vote integrity

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ELECTION-NOT-FOUND (err u101))
(define-constant ERR-ELECTION-NOT-ACTIVE (err u102))
(define-constant ERR-ALREADY-VOTED (err u103))
(define-constant ERR-INVALID-CANDIDATE (err u104))
(define-constant ERR-ELECTION-ENDED (err u105))
(define-constant ERR-INVALID-VOTER (err u106))
(define-constant ERR-ELECTION-ALREADY-EXISTS (err u107))
(define-constant ERR-INSUFFICIENT-PERMISSIONS (err u108))
(define-constant ERR-VOTING-PERIOD-ENDED (err u109))

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var election-counter uint u0)

;; Election status constants
(define-constant ELECTION-SETUP u0)
(define-constant ELECTION-ACTIVE u1)
(define-constant ELECTION-CLOSED u2)

;; Data maps
(define-map elections
  { election-id: uint }
  {
    title: (string-utf8 256),
    description: (string-utf8 1024),
    creator: principal,
    start-block: uint,
    end-block: uint,
    status: uint,
    total-votes: uint,
    candidates: (list 20 (string-utf8 128))
  }
)

(define-map election-voters
  { election-id: uint, voter: principal }
  {
    has-voted: bool,
    vote-hash: (buff 32),
    timestamp: uint
  }
)

(define-map candidate-votes
  { election-id: uint, candidate-index: uint }
  { vote-count: uint }
)

(define-map registered-voters
  { election-id: uint, voter: principal }
  {
    is-registered: bool,
    registration-timestamp: uint
  }
)

(define-map election-administrators
  { election-id: uint, admin: principal }
  { is-admin: bool }
)

;; Private helper functions
(define-private (is-contract-owner)
  (is-eq tx-sender (var-get contract-owner))
)

(define-private (is-election-admin (election-id uint))
  (default-to false
    (get is-admin (map-get? election-administrators { election-id: election-id, admin: tx-sender }))
  )
)

(define-private (is-voter-registered (election-id uint) (voter principal))
  (default-to false
    (get is-registered (map-get? registered-voters { election-id: election-id, voter: voter }))
  )
)

(define-private (has-voter-voted (election-id uint) (voter principal))
  (default-to false
    (get has-voted (map-get? election-voters { election-id: election-id, voter: voter }))
  )
)

(define-private (is-election-active (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election-data
      (and
        (is-eq (get status election-data) ELECTION-ACTIVE)
        (>= stacks-block-height (get start-block election-data))
        (<= stacks-block-height (get end-block election-data))
      )
    false
  )
)

(define-private (is-valid-candidate (election-id uint) (candidate-index uint))
  (match (map-get? elections { election-id: election-id })
    election-data
      (< candidate-index (len (get candidates election-data)))
    false
  )
)

(define-private (generate-vote-hash (election-id uint) (candidate-index uint) (voter principal) (nonce uint))
  (sha256 (concat
    (concat (unwrap-panic (to-consensus-buff? election-id)) (unwrap-panic (to-consensus-buff? candidate-index)))
    (concat (unwrap-panic (to-consensus-buff? voter)) (unwrap-panic (to-consensus-buff? nonce)))
  ))
)

;; Public functions

;; Create a new election
(define-public (create-election 
    (title (string-utf8 256)) 
    (description (string-utf8 1024)) 
    (duration-blocks uint) 
    (candidates (list 20 (string-utf8 128))))
  (let 
    (
      (election-id (+ (var-get election-counter) u1))
      (start-block (+ stacks-block-height u1))
      (end-block (+ stacks-block-height duration-blocks))
    )
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> (len candidates) u1) ERR-INVALID-CANDIDATE)
    (asserts! (> duration-blocks u0) ERR-ELECTION-ALREADY-EXISTS)
    
    (map-set elections
      { election-id: election-id }
      {
        title: title,
        description: description,
        creator: tx-sender,
        start-block: start-block,
        end-block: end-block,
        status: ELECTION-SETUP,
        total-votes: u0,
        candidates: candidates
      }
    )
    
    (map-set election-administrators
      { election-id: election-id, admin: tx-sender }
      { is-admin: true }
    )
    
    (var-set election-counter election-id)
    
    (ok election-id)
  )
)

;; Start an election
(define-public (start-election (election-id uint))
  (let
    (
      (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR-ELECTION-NOT-FOUND))
    )
    (asserts! (or (is-contract-owner) (is-election-admin election-id)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status election-data) ELECTION-SETUP) ERR-ELECTION-NOT-ACTIVE)
    
    (map-set elections
      { election-id: election-id }
      (merge election-data { status: ELECTION-ACTIVE })
    )
    
    (ok true)
  )
)

;; Register a voter for an election
(define-public (register-voter (election-id uint) (voter principal))
  (let
    (
      (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR-ELECTION-NOT-FOUND))
    )
    (asserts! (or (is-contract-owner) (is-election-admin election-id)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status election-data) ELECTION-SETUP) ERR-ELECTION-NOT-ACTIVE)
    
    (map-set registered-voters
      { election-id: election-id, voter: voter }
      {
        is-registered: true,
        registration-timestamp: stacks-block-height
      }
    )
    
    (ok true)
  )
)

;; Cast a vote
(define-public (cast-vote (election-id uint) (candidate-index uint) (nonce uint))
  (let
    (
      (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR-ELECTION-NOT-FOUND))
      (vote-hash (generate-vote-hash election-id candidate-index tx-sender nonce))
      (current-votes (default-to u0 
        (get vote-count (map-get? candidate-votes { election-id: election-id, candidate-index: candidate-index }))))
    )
    (asserts! (is-election-active election-id) ERR-ELECTION-NOT-ACTIVE)
    (asserts! (is-voter-registered election-id tx-sender) ERR-INVALID-VOTER)
    (asserts! (not (has-voter-voted election-id tx-sender)) ERR-ALREADY-VOTED)
    (asserts! (is-valid-candidate election-id candidate-index) ERR-INVALID-CANDIDATE)
    
    ;; Record the vote
    (map-set election-voters
      { election-id: election-id, voter: tx-sender }
      {
        has-voted: true,
        vote-hash: vote-hash,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update candidate vote count
    (map-set candidate-votes
      { election-id: election-id, candidate-index: candidate-index }
      { vote-count: (+ current-votes u1) }
    )
    
    ;; Update total votes count
    (map-set elections
      { election-id: election-id }
      (merge election-data { total-votes: (+ (get total-votes election-data) u1) })
    )
    
    (ok vote-hash)
  )
)

;; End an election
(define-public (end-election (election-id uint))
  (let
    (
      (election-data (unwrap! (map-get? elections { election-id: election-id }) ERR-ELECTION-NOT-FOUND))
    )
    (asserts! (or (is-contract-owner) (is-election-admin election-id)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status election-data) ELECTION-ACTIVE) ERR-ELECTION-NOT-ACTIVE)
    (asserts! (>= stacks-block-height (get end-block election-data)) ERR-VOTING-PERIOD-ENDED)
    
    (map-set elections
      { election-id: election-id }
      (merge election-data { status: ELECTION-CLOSED })
    )
    
    (ok true)
  )
)

;; Add election administrator
(define-public (add-election-admin (election-id uint) (admin principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-some (map-get? elections { election-id: election-id })) ERR-ELECTION-NOT-FOUND)
    
    (map-set election-administrators
      { election-id: election-id, admin: admin }
      { is-admin: true }
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get election details
(define-read-only (get-election (election-id uint))
  (map-get? elections { election-id: election-id })
)

;; Get candidate vote count
(define-read-only (get-candidate-votes (election-id uint) (candidate-index uint))
  (default-to u0
    (get vote-count (map-get? candidate-votes { election-id: election-id, candidate-index: candidate-index }))
  )
)

;; Get total election vote count
(define-read-only (get-total-votes (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election-data (get total-votes election-data)
    u0
  )
)

;; Check if voter has voted
(define-read-only (get-voter-status (election-id uint) (voter principal))
  (map-get? election-voters { election-id: election-id, voter: voter })
)

;; Check if voter is registered
(define-read-only (is-registered-voter (election-id uint) (voter principal))
  (is-voter-registered election-id voter)
)

;; Get current election counter
(define-read-only (get-election-counter)
  (var-get election-counter)
)

;; Verify vote hash
(define-read-only (verify-vote (election-id uint) (candidate-index uint) (voter principal) (nonce uint) (provided-hash (buff 32)))
  (is-eq provided-hash (generate-vote-hash election-id candidate-index voter nonce))
)
