;; Medical Privacy Coalition - Anonymous Health Research Contract
;; This contract manages privacy-preserving protocols for medical research participation

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-already-exists (err u203))
(define-constant err-invalid-parameters (err u204))
(define-constant err-insufficient-payment (err u205))
(define-constant err-study-closed (err u206))
(define-constant err-already-participated (err u207))
(define-constant err-quota-exceeded (err u208))

;; Data structures
(define-map research-studies
    uint
    {
        title: (string-ascii 200),
        description: (string-ascii 500),
        researcher: principal,
        compensation-amount: uint,
        max-participants: uint,
        current-participants: uint,
        study-hash: (string-ascii 64),
        created-at: uint,
        end-date: uint,
        status: uint, ;; 1=active, 2=paused, 3=completed, 4=cancelled
        privacy-level: uint, ;; 1=basic, 2=k-anonymous, 3=differential-privacy
        required-demographics: (list 10 (string-ascii 50))
    }
)

(define-map research-participants
    { study-id: uint, participant-hash: (string-ascii 64) }
    {
        encrypted-data-hash: (string-ascii 64),
        participation-date: uint,
        compensation-paid: bool,
        anonymity-score: uint,
        contribution-type: (string-ascii 50)
    }
)

(define-map researchers
    principal
    {
        name: (string-ascii 100),
        institution: (string-ascii 150),
        credentials: (string-ascii 200),
        verified: bool,
        reputation-score: uint,
        total-studies: uint,
        registered-at: uint
    }
)

(define-map participant-profiles
    principal
    {
        anonymous-id: (string-ascii 64),
        demographic-hash: (string-ascii 64),
        participation-count: uint,
        total-compensation: uint,
        privacy-preferences: uint,
        created-at: uint
    }
)

(define-map study-consent
    { study-id: uint, participant: principal }
    {
        consent-given: bool,
        consent-date: uint,
        data-usage-permissions: uint,
        withdrawal-date: uint,
        can-contact: bool
    }
)

(define-map anonymization-pools
    uint
    {
        pool-size: uint,
        k-value: uint,
        epsilon: uint, ;; For differential privacy
        active-participants: (list 1000 (string-ascii 64))
    }
)

(define-map data-contributions
    uint
    {
        study-id: uint,
        contributor-hash: (string-ascii 64),
        data-hash: (string-ascii 64),
        contribution-type: (string-ascii 50),
        anonymity-guarantees: uint,
        timestamp: uint,
        validated: bool
    }
)

;; Storage variables
(define-data-var next-study-id uint u1)
(define-data-var next-contribution-id uint u1)
(define-data-var next-pool-id uint u1)
(define-data-var platform-fee-percentage uint u500) ;; 5% in basis points
(define-data-var min-compensation uint u100000) ;; 0.1 STX in microSTX
(define-data-var min-k-anonymity uint u5)
(define-data-var max-epsilon uint u100) ;; Maximum epsilon for differential privacy

;; Public functions

;; Register as a researcher
(define-public (register-researcher
    (name (string-ascii 100))
    (institution (string-ascii 150))
    (credentials (string-ascii 200))
)
    (let (
        (researcher tx-sender)
        (current-time u1)
    )
        (asserts! (is-none (map-get? researchers researcher)) err-already-exists)
        
        (map-set researchers researcher {
            name: name,
            institution: institution,
            credentials: credentials,
            verified: false,
            reputation-score: u50,
            total-studies: u0,
            registered-at: current-time
        })
        
        (ok researcher)
    )
)

;; Create a new research study
(define-public (create-research-study
    (title (string-ascii 200))
    (description (string-ascii 500))
    (compensation-amount uint)
    (max-participants uint)
    (duration uint)
    (privacy-level uint)
    (required-demographics (list 10 (string-ascii 50)))
)
    (let (
        (researcher tx-sender)
        (study-id (var-get next-study-id))
        (current-time u1)
        (end-date (+ current-time duration))
        (total-cost (* compensation-amount max-participants))
        (platform-fee (/ (* total-cost (var-get platform-fee-percentage)) u10000))
        (total-payment (+ total-cost platform-fee))
        (researcher-data (unwrap! (map-get? researchers researcher) err-unauthorized))
    )
        (asserts! (get verified researcher-data) err-unauthorized)
        (asserts! (>= compensation-amount (var-get min-compensation)) err-invalid-parameters)
        (asserts! (> max-participants u0) err-invalid-parameters)
        (asserts! (<= privacy-level u3) err-invalid-parameters)
        (asserts! (> duration u0) err-invalid-parameters)
        
        ;; Transfer payment for study
        (try! (stx-transfer? total-payment researcher (as-contract tx-sender)))
        
        (map-set research-studies study-id {
            title: title,
            description: description,
            researcher: researcher,
            compensation-amount: compensation-amount,
            max-participants: max-participants,
            current-participants: u0,
            study-hash: "generated-hash",
            created-at: current-time,
            end-date: end-date,
            status: u1,
            privacy-level: privacy-level,
            required-demographics: required-demographics
        })
        
        ;; Update researcher stats
        (map-set researchers researcher 
            (merge researcher-data { total-studies: (+ (get total-studies researcher-data) u1) })
        )
        
        (var-set next-study-id (+ study-id u1))
        (ok study-id)
    )
)

;; Register participant profile
(define-public (register-participant
    (demographic-hash (string-ascii 64))
    (privacy-preferences uint)
)
    (let (
        (participant tx-sender)
        (current-time u1)
        (anonymous-id demographic-hash)
    )
        (asserts! (is-none (map-get? participant-profiles participant)) err-already-exists)
        (asserts! (<= privacy-preferences u3) err-invalid-parameters)
        
        (map-set participant-profiles participant {
            anonymous-id: (unwrap! (as-max-len? anonymous-id u64) (err u1)),
            demographic-hash: demographic-hash,
            participation-count: u0,
            total-compensation: u0,
            privacy-preferences: privacy-preferences,
            created-at: current-time
        })
        
        (ok participant)
    )
)

;; Give consent for study participation
(define-public (give-study-consent
    (study-id uint)
    (data-usage-permissions uint)
    (can-contact bool)
)
    (let (
        (participant tx-sender)
        (current-time u1)
        (study (unwrap! (map-get? research-studies study-id) err-not-found))
        (participant-profile (unwrap! (map-get? participant-profiles participant) err-unauthorized))
    )
        (asserts! (is-eq (get status study) u1) err-study-closed)
        (asserts! (< current-time (get end-date study)) err-study-closed)
        (asserts! (is-none (map-get? study-consent { study-id: study-id, participant: participant })) err-already-participated)
        
        (map-set study-consent { study-id: study-id, participant: participant } {
            consent-given: true,
            consent-date: current-time,
            data-usage-permissions: data-usage-permissions,
            withdrawal-date: u0,
            can-contact: can-contact
        })
        
        (ok true)
    )
)

;; Participate in research study
(define-public (participate-in-study
    (study-id uint)
    (encrypted-data-hash (string-ascii 64))
    (contribution-type (string-ascii 50))
)
    (let (
        (participant tx-sender)
        (current-time u1)
        (study (unwrap! (map-get? research-studies study-id) err-not-found))
        (participant-profile (unwrap! (map-get? participant-profiles participant) err-unauthorized))
        (consent (unwrap! (map-get? study-consent { study-id: study-id, participant: participant }) err-unauthorized))
        (participant-hash (get anonymous-id participant-profile))
    )
        (asserts! (is-eq (get status study) u1) err-study-closed)
        (asserts! (< current-time (get end-date study)) err-study-closed)
        (asserts! (get consent-given consent) err-unauthorized)
        (asserts! (< (get current-participants study) (get max-participants study)) err-quota-exceeded)
        (asserts! (is-none (map-get? research-participants { study-id: study-id, participant-hash: participant-hash })) err-already-participated)
        
        ;; Add participant to study
        (map-set research-participants { study-id: study-id, participant-hash: participant-hash } {
            encrypted-data-hash: encrypted-data-hash,
            participation-date: current-time,
            compensation-paid: false,
            anonymity-score: (calculate-anonymity-score (get privacy-level study) (get current-participants study)),
            contribution-type: contribution-type
        })
        
        ;; Update study participant count
        (map-set research-studies study-id 
            (merge study { current-participants: (+ (get current-participants study) u1) })
        )
        
        ;; Update participant profile
        (map-set participant-profiles participant 
            (merge participant-profile { 
                participation-count: (+ (get participation-count participant-profile) u1)
            })
        )
        
        ;; Create data contribution record
        (unwrap! (create-data-contribution study-id participant-hash encrypted-data-hash contribution-type (get privacy-level study)) (err u210))
        
        ;; Pay compensation
        (unwrap! (pay-participant-compensation study-id participant-hash) (err u211))
        
        (ok true)
    )
)

;; Withdraw from study
(define-public (withdraw-from-study (study-id uint))
    (let (
        (participant tx-sender)
        (current-time u1)
        (consent (unwrap! (map-get? study-consent { study-id: study-id, participant: participant }) err-not-found))
    )
        (asserts! (is-eq (get withdrawal-date consent) u0) err-not-found)
        
        (map-set study-consent { study-id: study-id, participant: participant }
            (merge consent { 
                consent-given: false,
                withdrawal-date: current-time
            })
        )
        
        (ok true)
    )
)

;; Verify researcher (admin only)
(define-public (verify-researcher (researcher principal))
    (let (
        (researcher-data (unwrap! (map-get? researchers researcher) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set researchers researcher (merge researcher-data { verified: true }))
        (ok true)
    )
)

;; Update study status (researcher only)
(define-public (update-study-status (study-id uint) (new-status uint))
    (let (
        (study (unwrap! (map-get? research-studies study-id) err-not-found))
    )
        (asserts! (is-eq tx-sender (get researcher study)) err-unauthorized)
        (asserts! (<= new-status u4) err-invalid-parameters)
        
        (map-set research-studies study-id (merge study { status: new-status }))
        (ok true)
    )
)

;; Create anonymization pool
(define-public (create-anonymization-pool
    (k-value uint)
    (epsilon uint)
)
    (let (
        (pool-id (var-get next-pool-id))
    )
        (asserts! (>= k-value (var-get min-k-anonymity)) err-invalid-parameters)
        (asserts! (<= epsilon (var-get max-epsilon)) err-invalid-parameters)
        
        (map-set anonymization-pools pool-id {
            pool-size: u0,
            k-value: k-value,
            epsilon: epsilon,
            active-participants: (list)
        })
        
        (var-set next-pool-id (+ pool-id u1))
        (ok pool-id)
    )
)

;; Read-only functions

;; Get research study
(define-read-only (get-research-study (study-id uint))
    (map-get? research-studies study-id)
)

;; Get researcher info
(define-read-only (get-researcher (researcher principal))
    (map-get? researchers researcher)
)

;; Get participant profile
(define-read-only (get-participant-profile (participant principal))
    (if (is-eq tx-sender participant)
        (map-get? participant-profiles participant)
        none
    )
)

;; Get study consent
(define-read-only (get-study-consent (study-id uint) (participant principal))
    (if (or (is-eq tx-sender participant)
            (is-eq tx-sender (get researcher (unwrap! (map-get? research-studies study-id) none))))
        (map-get? study-consent { study-id: study-id, participant: participant })
        none
    )
)

;; Get anonymization pool
(define-read-only (get-anonymization-pool (pool-id uint))
    (map-get? anonymization-pools pool-id)
)

;; Get data contribution
(define-read-only (get-data-contribution (contribution-id uint))
    (map-get? data-contributions contribution-id)
)

;; Check study eligibility
(define-read-only (check-study-eligibility (study-id uint) (participant principal))
    (let (
        (study (map-get? research-studies study-id))
        (participant-profile (map-get? participant-profiles participant))
    )
        (match study some-study
            (and 
                (is-eq (get status some-study) u1)
                (< (get current-participants some-study) (get max-participants some-study))
                (is-some participant-profile)
            )
            false
        )
    )
)

;; Private functions

;; Calculate anonymity score
(define-private (calculate-anonymity-score (privacy-level uint) (participant-count uint))
    (if (<= privacy-level u1)
        u10
        (if (is-eq privacy-level u2)
            (if (< (* participant-count u2) u100) (* participant-count u2) u100)
            (if (< (* participant-count u5) u100) (* participant-count u5) u100)
        )
    )
)

;; Create data contribution record
(define-private (create-data-contribution 
    (study-id uint)
    (contributor-hash (string-ascii 64))
    (data-hash (string-ascii 64))
    (contribution-type (string-ascii 50))
    (privacy-level uint)
)
    (let (
        (contribution-id (var-get next-contribution-id))
        (current-time u1)
    )
        (map-set data-contributions contribution-id {
            study-id: study-id,
            contributor-hash: contributor-hash,
            data-hash: data-hash,
            contribution-type: contribution-type,
            anonymity-guarantees: privacy-level,
            timestamp: current-time,
            validated: false
        })
        
        (var-set next-contribution-id (+ contribution-id u1))
        (ok contribution-id)
    )
)

;; Pay participant compensation
(define-private (pay-participant-compensation (study-id uint) (participant-hash (string-ascii 64)))
    (let (
        (study (unwrap! (map-get? research-studies study-id) err-not-found))
        (compensation (get compensation-amount study))
    )
        ;; Mark compensation as paid
        (map-set research-participants { study-id: study-id, participant-hash: participant-hash }
            (merge 
                (unwrap! (map-get? research-participants { study-id: study-id, participant-hash: participant-hash }) err-not-found)
                { compensation-paid: true }
            )
        )
        
        ;; Transfer compensation from contract to participant
        (as-contract (stx-transfer? compensation tx-sender tx-sender))
    )
)

;; Administrative functions

;; Update platform fee (owner only)
(define-public (update-platform-fee-percentage (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u2000) err-invalid-parameters) ;; Max 20%
        (var-set platform-fee-percentage new-fee)
        (ok true)
    )
)

;; Update minimum compensation (owner only)
(define-public (update-min-compensation (new-amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set min-compensation new-amount)
        (ok true)
    )
)

;; title: anonymous-health-research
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

