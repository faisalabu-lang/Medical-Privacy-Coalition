;; Medical Privacy Coalition - Encrypted Health Records Contract
;; This contract manages patient-controlled encrypted medical data storage and sharing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-permission (err u104))
(define-constant err-expired-access (err u105))
(define-constant err-insufficient-payment (err u106))

;; Data structures
(define-map patient-records
    principal
    {
        encrypted-data-hash: (string-ascii 64),
        metadata: (string-ascii 256),
        created-at: uint,
        last-updated: uint,
        access-level: uint,
        emergency-contacts: (list 5 principal)
    }
)

(define-map access-permissions
    { patient: principal, accessor: principal }
    {
        permission-level: uint, ;; 1=read, 2=read-write, 3=emergency
        granted-at: uint,
        expires-at: uint,
        access-count: uint,
        max-access-count: uint
    }
)

(define-map healthcare-providers
    principal
    {
        name: (string-ascii 100),
        license-number: (string-ascii 50),
        verified: bool,
        registered-at: uint,
        reputation-score: uint
    }
)

(define-map audit-log
    uint
    {
        patient: principal,
        accessor: principal,
        action: (string-ascii 50),
        timestamp: uint,
        data-hash: (string-ascii 64)
    }
)

(define-map emergency-access-requests
    { patient: principal, requester: principal }
    {
        reason: (string-ascii 200),
        requested-at: uint,
        approved: bool,
        expires-at: uint
    }
)

;; Storage variables
(define-data-var next-audit-id uint u1)
(define-data-var platform-fee uint u1000000) ;; 1 STX in microSTX
(define-data-var emergency-access-duration uint u86400) ;; 24 hours in seconds

;; Public functions

;; Register a new patient record
(define-public (register-patient-record 
    (encrypted-data-hash (string-ascii 64))
    (metadata (string-ascii 256))
    (access-level uint)
    (emergency-contacts (list 5 principal))
)
    (let (
        (patient tx-sender)
        (current-time u1)
    )
        (asserts! (is-none (map-get? patient-records patient)) err-already-exists)
        (asserts! (<= access-level u3) err-invalid-permission)
        (asserts! (>= (len encrypted-data-hash) u32) (err u107))
        
        (map-set patient-records patient {
            encrypted-data-hash: encrypted-data-hash,
            metadata: metadata,
            created-at: current-time,
            last-updated: current-time,
            access-level: access-level,
            emergency-contacts: emergency-contacts
        })
        
        (unwrap! (log-audit-entry patient patient "REGISTER_RECORD" encrypted-data-hash) (err u110))
        (ok patient)
    )
)

;; Update patient record
(define-public (update-patient-record 
    (encrypted-data-hash (string-ascii 64))
    (metadata (string-ascii 256))
)
    (let (
        (patient tx-sender)
        (current-time u1)
        (existing-record (unwrap! (map-get? patient-records patient) err-not-found))
    )
        (map-set patient-records patient (merge existing-record {
            encrypted-data-hash: encrypted-data-hash,
            metadata: metadata,
            last-updated: current-time
        }))
        
        (unwrap! (log-audit-entry patient patient "UPDATE_RECORD" encrypted-data-hash) (err u110))
        (ok true)
    )
)

;; Grant access permission to healthcare provider
(define-public (grant-access-permission
    (accessor principal)
    (permission-level uint)
    (duration uint)
    (max-access-count uint)
)
    (let (
        (patient tx-sender)
        (current-time u1)
        (expires-at (+ current-time duration))
    )
        (asserts! (is-some (map-get? patient-records patient)) err-not-found)
        (asserts! (<= permission-level u3) err-invalid-permission)
        (asserts! (> duration u0) (err u108))
        (asserts! (> max-access-count u0) (err u109))
        
        (map-set access-permissions { patient: patient, accessor: accessor } {
            permission-level: permission-level,
            granted-at: current-time,
            expires-at: expires-at,
            access-count: u0,
            max-access-count: max-access-count
        })
        
        (unwrap! (log-audit-entry patient accessor "GRANT_ACCESS" "") (err u110))
        (ok true)
    )
)

;; Revoke access permission
(define-public (revoke-access-permission (accessor principal))
    (let (
        (patient tx-sender)
    )
        (asserts! (is-some (map-get? access-permissions { patient: patient, accessor: accessor })) err-not-found)
        
        (map-delete access-permissions { patient: patient, accessor: accessor })
        (unwrap! (log-audit-entry patient accessor "REVOKE_ACCESS" "") (err u110))
        (ok true)
    )
)

;; Access patient record (for healthcare providers)
(define-public (access-patient-record (patient principal))
    (let (
        (accessor tx-sender)
        (current-time u1)
        (permission (unwrap! (map-get? access-permissions { patient: patient, accessor: accessor }) err-unauthorized))
        (record (unwrap! (map-get? patient-records patient) err-not-found))
    )
        (asserts! (< current-time (get expires-at permission)) err-expired-access)
        (asserts! (< (get access-count permission) (get max-access-count permission)) err-expired-access)
        
        ;; Update access count
        (map-set access-permissions { patient: patient, accessor: accessor }
            (merge permission { access-count: (+ (get access-count permission) u1) })
        )
        
        (unwrap! (log-audit-entry patient accessor "ACCESS_RECORD" (get encrypted-data-hash record)) (err u110))
        (ok record)
    )
)

;; Register healthcare provider
(define-public (register-healthcare-provider
    (name (string-ascii 100))
    (license-number (string-ascii 50))
)
    (let (
        (provider tx-sender)
        (current-time u1)
    )
        (asserts! (is-none (map-get? healthcare-providers provider)) err-already-exists)
        (try! (stx-transfer? (var-get platform-fee) provider contract-owner))
        
        (map-set healthcare-providers provider {
            name: name,
            license-number: license-number,
            verified: false,
            registered-at: current-time,
            reputation-score: u50
        })
        
        (ok provider)
    )
)

;; Verify healthcare provider (admin only)
(define-public (verify-healthcare-provider (provider principal))
    (let (
        (existing-provider (unwrap! (map-get? healthcare-providers provider) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set healthcare-providers provider (merge existing-provider { verified: true }))
        (ok true)
    )
)

;; Request emergency access
(define-public (request-emergency-access
    (patient principal)
    (reason (string-ascii 200))
)
    (let (
        (requester tx-sender)
        (current-time u1)
        (expires-at (+ current-time (var-get emergency-access-duration)))
        (provider (unwrap! (map-get? healthcare-providers requester) err-unauthorized))
    )
        (asserts! (get verified provider) err-unauthorized)
        (asserts! (is-some (map-get? patient-records patient)) err-not-found)
        
        (map-set emergency-access-requests { patient: patient, requester: requester } {
            reason: reason,
            requested-at: current-time,
            approved: false,
            expires-at: expires-at
        })
        
        (unwrap! (log-audit-entry patient requester "EMERGENCY_ACCESS_REQUEST" "") (err u110))
        (ok true)
    )
)

;; Approve emergency access (patient or emergency contact)
(define-public (approve-emergency-access (requester principal))
    (let (
        (patient tx-sender)
        (request (unwrap! (map-get? emergency-access-requests { patient: patient, requester: requester }) err-not-found))
        (record (unwrap! (map-get? patient-records patient) err-not-found))
        (current-time u1)
    )
        (asserts! (< current-time (get expires-at request)) err-expired-access)
        (asserts! (or (is-eq tx-sender patient)
                     (is-some (index-of (get emergency-contacts record) tx-sender)))
                 err-unauthorized)
        
        (map-set emergency-access-requests { patient: patient, requester: requester }
            (merge request { approved: true })
        )
        
        ;; Grant temporary emergency access
        (try! (grant-access-permission requester u3 (var-get emergency-access-duration) u10))
        (unwrap! (log-audit-entry patient requester "EMERGENCY_ACCESS_APPROVED" "") (err u110))
        (ok true)
    )
)

;; Read-only functions

;; Get patient record (for patient only)
(define-read-only (get-patient-record (patient principal))
    (if (is-eq tx-sender patient)
        (map-get? patient-records patient)
        none
    )
)

;; Get healthcare provider info
(define-read-only (get-healthcare-provider (provider principal))
    (map-get? healthcare-providers provider)
)

;; Get access permission
(define-read-only (get-access-permission (patient principal) (accessor principal))
    (map-get? access-permissions { patient: patient, accessor: accessor })
)

;; Get audit log entry
(define-read-only (get-audit-log-entry (audit-id uint))
    (map-get? audit-log audit-id)
)

;; Check if access is valid
(define-read-only (is-access-valid (patient principal) (accessor principal))
    (match (map-get? access-permissions { patient: patient, accessor: accessor })
        permission 
        (let (
            (current-time u1)
        )
            (and 
                (< current-time (get expires-at permission))
                (< (get access-count permission) (get max-access-count permission))
            )
        )
        false
    )
)

;; Get emergency access request
(define-read-only (get-emergency-access-request (patient principal) (requester principal))
    (map-get? emergency-access-requests { patient: patient, requester: requester })
)

;; Private functions

;; Log audit entry
(define-private (log-audit-entry 
    (patient principal)
    (accessor principal)
    (action (string-ascii 50))
    (data-hash (string-ascii 64))
)
    (let (
        (audit-id (var-get next-audit-id))
        (current-time u1)
    )
        (map-set audit-log audit-id {
            patient: patient,
            accessor: accessor,
            action: action,
            timestamp: current-time,
            data-hash: data-hash
        })
        
        (var-set next-audit-id (+ audit-id u1))
        (ok audit-id)
    )
)

;; Administrative functions

;; Update platform fee (owner only)
(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set platform-fee new-fee)
        (ok true)
    )
)

;; Update emergency access duration (owner only)
(define-public (update-emergency-access-duration (new-duration uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set emergency-access-duration new-duration)
        (ok true)
    )
)


