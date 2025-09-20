;; Proposal Governance System Contract
;; Decentralized proposal submission and voting for organizational decision-making

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-PROPOSAL-NOT-FOUND (err u201))
(define-constant ERR-PROPOSAL-NOT-ACTIVE (err u202))
(define-constant ERR-ALREADY-VOTED (err u203))
(define-constant ERR-INVALID-VOTE (err u204))
(define-constant ERR-PROPOSAL-ENDED (err u205))
(define-constant ERR-NOT-MEMBER (err u206))
(define-constant ERR-PROPOSAL-ALREADY-EXECUTED (err u207))
(define-constant ERR-INSUFFICIENT-QUORUM (err u208))
(define-constant ERR-PROPOSAL-REJECTED (err u209))
(define-constant ERR-INVALID-DURATION (err u210))

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var proposal-counter uint u0)
(define-data-var governance-token-supply uint u1000000)
(define-data-var min-proposal-deposit uint u1000)
(define-data-var quorum-threshold uint u5000) ;; 50% in basis points (10000 = 100%)
(define-data-var voting-delay uint u144) ;; ~1 day in blocks

;; Proposal status constants
(define-constant PROPOSAL-PENDING u0)
(define-constant PROPOSAL-ACTIVE u1)
(define-constant PROPOSAL-PASSED u2)
(define-constant PROPOSAL-REJECTED u3)
(define-constant PROPOSAL-EXECUTED u4)
(define-constant PROPOSAL-CANCELLED u5)

;; Vote type constants
(define-constant VOTE-YES u1)
(define-constant VOTE-NO u2)
(define-constant VOTE-ABSTAIN u3)

;; Data maps
(define-map proposals
  { proposal-id: uint }
  {
    title: (string-utf8 256),
    description: (string-utf8 2048),
    proposer: principal,
    creation-block: uint,
    voting-start-block: uint,
    voting-end-block: uint,
    status: uint,
    yes-votes: uint,
    no-votes: uint,
    abstain-votes: uint,
    total-votes: uint,
    deposit-amount: uint,
    execution-data: (optional (buff 2048))
  }
)

(define-map proposal-votes
  { proposal-id: uint, voter: principal }
  {
    vote: uint,
    voting-power: uint,
    timestamp: uint
  }
)

(define-map governance-members
  { member: principal }
  {
    is-member: bool,
    voting-power: uint,
    join-timestamp: uint,
    reputation-score: uint
  }
)

(define-map member-deposits
  { member: principal }
  { total-deposited: uint }
)

(define-map governance-settings
  { setting-name: (string-ascii 64) }
  { setting-value: uint }
)

(define-map proposal-categories
  { category-id: uint }
  {
    category-name: (string-utf8 128),
    required-quorum: uint,
    voting-period: uint
  }
)

;; Private helper functions
(define-private (is-contract-owner)
  (is-eq tx-sender (var-get contract-owner))
)

(define-private (is-governance-member (member principal))
  (default-to false
    (get is-member (map-get? governance-members { member: member }))
  )
)

(define-private (get-voting-power (member principal))
  (default-to u0
    (get voting-power (map-get? governance-members { member: member }))
  )
)

(define-private (has-member-voted (proposal-id uint) (member principal))
  (is-some (map-get? proposal-votes { proposal-id: proposal-id, voter: member }))
)

(define-private (is-proposal-active (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (and
        (is-eq (get status proposal-data) PROPOSAL-ACTIVE)
        (>= stacks-block-height (get voting-start-block proposal-data))
        (<= stacks-block-height (get voting-end-block proposal-data))
      )
    false
  )
)

(define-private (calculate-quorum-reached (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let
        (
          (total-participating-votes (+ (+ (get yes-votes proposal-data) (get no-votes proposal-data)) (get abstain-votes proposal-data)))
          (quorum-required (/ (* (var-get governance-token-supply) (var-get quorum-threshold)) u10000))
        )
        (>= total-participating-votes quorum-required)
      )
    false
  )
)

(define-private (calculate-proposal-result (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal-data
      (let
        (
          (yes-votes (get yes-votes proposal-data))
          (no-votes (get no-votes proposal-data))
          (total-decisive-votes (+ yes-votes no-votes))
        )
        (and (> total-decisive-votes u0) (> yes-votes no-votes))
      )
    false
  )
)

(define-private (update-reputation (member principal) (reputation-change int))
  (let
    (
      (current-member-data (unwrap! (map-get? governance-members { member: member }) false))
      (current-reputation (get reputation-score current-member-data))
      (new-reputation (if (>= reputation-change 0)
          (+ current-reputation (to-uint reputation-change))
          (if (>= current-reputation (to-uint (* reputation-change -1)))
              (- current-reputation (to-uint (* reputation-change -1)))
              u0)))
    )
    (map-set governance-members
      { member: member }
      (merge current-member-data { reputation-score: new-reputation })
    )
    true
  )
)

;; Public functions

;; Add a governance member
(define-public (add-governance-member (member principal) (initial-voting-power uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (> initial-voting-power u0) ERR-INVALID-VOTE)
    
    (map-set governance-members
      { member: member }
      {
        is-member: true,
        voting-power: initial-voting-power,
        join-timestamp: stacks-block-height,
        reputation-score: u100
      }
    )
    
    (ok true)
  )
)

;; Create a new proposal
(define-public (create-proposal 
    (title (string-utf8 256)) 
    (description (string-utf8 2048)) 
    (voting-period-blocks uint)
    (category-id uint)
    (execution-data (optional (buff 2048))))
  (let 
    (
      (proposal-id (+ (var-get proposal-counter) u1))
      (creation-block stacks-block-height)
      (voting-start-block (+ stacks-block-height (var-get voting-delay)))
      (voting-end-block (+ voting-start-block voting-period-blocks))
      (deposit-required (var-get min-proposal-deposit))
    )
    (asserts! (is-governance-member tx-sender) ERR-NOT-MEMBER)
    (asserts! (> voting-period-blocks u0) ERR-INVALID-DURATION)
    (asserts! (>= (get-voting-power tx-sender) deposit-required) ERR-NOT-AUTHORIZED)
    
    (map-set proposals
      { proposal-id: proposal-id }
      {
        title: title,
        description: description,
        proposer: tx-sender,
        creation-block: creation-block,
        voting-start-block: voting-start-block,
        voting-end-block: voting-end-block,
        status: PROPOSAL-PENDING,
        yes-votes: u0,
        no-votes: u0,
        abstain-votes: u0,
        total-votes: u0,
        deposit-amount: deposit-required,
        execution-data: execution-data
      }
    )
    
    ;; Update member's deposit tracking
    (let
      (
        (current-deposits (default-to u0 (get total-deposited (map-get? member-deposits { member: tx-sender }))))
      )
      (map-set member-deposits
        { member: tx-sender }
        { total-deposited: (+ current-deposits deposit-required) }
      )
    )
    
    (var-set proposal-counter proposal-id)
    
    (ok proposal-id)
  )
)

;; Activate a proposal for voting
(define-public (activate-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
    )
    (asserts! (or (is-contract-owner) (is-eq tx-sender (get proposer proposal-data))) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status proposal-data) PROPOSAL-PENDING) ERR-PROPOSAL-NOT-ACTIVE)
    (asserts! (>= stacks-block-height (get voting-start-block proposal-data)) ERR-PROPOSAL-NOT-ACTIVE)
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal-data { status: PROPOSAL-ACTIVE })
    )
    
    (ok true)
  )
)

;; Cast a vote on a proposal
(define-public (cast-proposal-vote (proposal-id uint) (vote uint))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
      (voter-power (get-voting-power tx-sender))
    )
    (asserts! (is-governance-member tx-sender) ERR-NOT-MEMBER)
    (asserts! (is-proposal-active proposal-id) ERR-PROPOSAL-NOT-ACTIVE)
    (asserts! (not (has-member-voted proposal-id tx-sender)) ERR-ALREADY-VOTED)
    (asserts! (or (is-eq vote VOTE-YES) (or (is-eq vote VOTE-NO) (is-eq vote VOTE-ABSTAIN))) ERR-INVALID-VOTE)
    (asserts! (> voter-power u0) ERR-NOT-AUTHORIZED)
    
    ;; Record the vote
    (map-set proposal-votes
      { proposal-id: proposal-id, voter: tx-sender }
      {
        vote: vote,
        voting-power: voter-power,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update proposal vote tallies
    (let
      (
        (updated-proposal
          (if (is-eq vote VOTE-YES)
              (merge proposal-data 
                {
                  yes-votes: (+ (get yes-votes proposal-data) voter-power),
                  total-votes: (+ (get total-votes proposal-data) voter-power)
                })
              (if (is-eq vote VOTE-NO)
                  (merge proposal-data 
                    {
                      no-votes: (+ (get no-votes proposal-data) voter-power),
                      total-votes: (+ (get total-votes proposal-data) voter-power)
                    })
                  (merge proposal-data 
                    {
                      abstain-votes: (+ (get abstain-votes proposal-data) voter-power),
                      total-votes: (+ (get total-votes proposal-data) voter-power)
                    }))))
      )
      (map-set proposals { proposal-id: proposal-id } updated-proposal)
    )
    
    ;; Update voter reputation for participation
    (update-reputation tx-sender 1)
    
    (ok true)
  )
)

;; Finalize a proposal after voting period ends
(define-public (finalize-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
    )
    (asserts! (is-eq (get status proposal-data) PROPOSAL-ACTIVE) ERR-PROPOSAL-NOT-ACTIVE)
    (asserts! (> stacks-block-height (get voting-end-block proposal-data)) ERR-PROPOSAL-NOT-ACTIVE)
    
    (let
      (
        (quorum-reached (calculate-quorum-reached proposal-id))
        (proposal-passed (calculate-proposal-result proposal-id))
        (final-status (if (and quorum-reached proposal-passed) PROPOSAL-PASSED PROPOSAL-REJECTED))
      )
      
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal-data { status: final-status })
      )
      
      ;; Return deposit if proposal passed
      (if (is-eq final-status PROPOSAL-PASSED)
          (update-reputation (get proposer proposal-data) 5)
          (update-reputation (get proposer proposal-data) -2))
      
      (ok final-status)
    )
  )
)

;; Execute a passed proposal
(define-public (execute-proposal (proposal-id uint))
  (let
    (
      (proposal-data (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-PROPOSAL-NOT-FOUND))
    )
    (asserts! (is-eq (get status proposal-data) PROPOSAL-PASSED) ERR-PROPOSAL-REJECTED)
    (asserts! (or (is-contract-owner) (is-eq tx-sender (get proposer proposal-data))) ERR-NOT-AUTHORIZED)
    
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal-data { status: PROPOSAL-EXECUTED })
    )
    
    (ok true)
  )
)

;; Update governance settings
(define-public (update-governance-setting (setting-name (string-ascii 64)) (new-value uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    
    (map-set governance-settings
      { setting-name: setting-name }
      { setting-value: new-value }
    )
    
    ;; Update relevant data variables based on setting name
    (if (is-eq setting-name "quorum-threshold")
        (var-set quorum-threshold new-value)
        (if (is-eq setting-name "min-proposal-deposit")
            (var-set min-proposal-deposit new-value)
            (if (is-eq setting-name "voting-delay")
                (var-set voting-delay new-value)
                true)))
    
    (ok true)
  )
)

;; Read-only functions

;; Get proposal details
(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

;; Get vote details for a specific voter and proposal
(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

;; Get governance member details
(define-read-only (get-governance-member (member principal))
  (map-get? governance-members { member: member })
)

;; Check if proposal has reached quorum
(define-read-only (has-quorum (proposal-id uint))
  (calculate-quorum-reached proposal-id)
)

;; Get proposal result without finalizing
(define-read-only (get-proposal-result (proposal-id uint))
  (calculate-proposal-result proposal-id)
)

;; Get current governance settings
(define-read-only (get-governance-setting (setting-name (string-ascii 64)))
  (map-get? governance-settings { setting-name: setting-name })
)

;; Get proposal counter
(define-read-only (get-proposal-counter)
  (var-get proposal-counter)
)

;; Get current quorum threshold
(define-read-only (get-quorum-threshold)
  (var-get quorum-threshold)
)

;; Get minimum proposal deposit
(define-read-only (get-min-proposal-deposit)
  (var-get min-proposal-deposit)
)

;; Check if member has voted on proposal
(define-read-only (has-voted (proposal-id uint) (member principal))
  (has-member-voted proposal-id member)
)

;; Get voting power for a member
(define-read-only (get-member-voting-power (member principal))
  (get-voting-power member)
)
