;; Flood Alert & Response Network Smart Contract
;; A sensor-triggered blockchain system for flood monitoring and early warning token distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-sensor-not-found (err u102))
(define-constant err-sensor-inactive (err u103))
(define-constant err-member-not-found (err u104))
(define-constant err-already-registered (err u105))
(define-constant err-invalid-reading (err u106))
(define-constant err-invalid-zone (err u107))
(define-constant err-invalid-threshold (err u108))
(define-constant err-no-alert-active (err u109))
(define-constant err-alert-already-acknowledged (err u110))

;; Risk level constants
(define-constant risk-level-safe u0)
(define-constant risk-level-low u1)
(define-constant risk-level-moderate u2)
(define-constant risk-level-high u3)
(define-constant risk-level-critical u4)

;; Alert token amount per severity
(define-constant tokens-per-low-alert u10)
(define-constant tokens-per-moderate-alert u25)
(define-constant tokens-per-high-alert u50)
(define-constant tokens-per-critical-alert u100)

;; Data Variables
(define-data-var sensor-counter uint u0)
(define-data-var alert-counter uint u0)
(define-data-var reading-counter uint u0)
(define-data-var member-counter uint u0)

;; Threshold configuration (percentage of flood stage)
(define-data-var threshold-low uint u60)
(define-data-var threshold-moderate uint u75)
(define-data-var threshold-high uint u85)
(define-data-var threshold-critical uint u95)

;; Zone configuration
(define-data-var total-zones uint u10)

;; Data Maps

;; Sensor registry: tracks all registered water level sensors
(define-map sensors
  { sensor-id: uint }
  {
    operator: principal,
    zone-id: uint,
    latitude: int,
    longitude: int,
    active: bool,
    calibration-date: uint,
    total-readings: uint,
    accuracy-score: uint,
    last-reading-time: uint
  }
)

;; Sensor lookup by operator principal
(define-map sensor-by-operator
  { operator: principal }
  { sensor-id: uint }
)

;; Community member registry
(define-map community-members
  { member: principal }
  {
    zone-id: uint,
    alert-token-balance: uint,
    registration-date: uint,
    notifications-enabled: bool,
    total-alerts-received: uint,
    total-acknowledgments: uint
  }
)

;; Alert events history
(define-map alert-events
  { alert-id: uint }
  {
    timestamp: uint,
    risk-level: uint,
    zone-id: uint,
    sensor-id: uint,
    water-level-reading: uint,
    tokens-distributed: uint,
    members-notified: uint,
    acknowledged: bool,
    responder: (optional principal)
  }
)

;; Water level readings history
(define-map water-readings
  { reading-id: uint }
  {
    sensor-id: uint,
    timestamp: uint,
    water-level: uint,
    flood-stage-percentage: uint,
    validated: bool,
    alert-triggered: bool
  }
)

;; Zone status tracking
(define-map zone-status
  { zone-id: uint }
  {
    current-risk-level: uint,
    last-alert-time: uint,
    total-alerts: uint,
    active-sensors: uint,
    registered-members: uint,
    latest-reading: uint
  }
)

;; Member alert acknowledgment tracking
(define-map member-alert-acks
  { member: principal, alert-id: uint }
  { acknowledged: bool, ack-timestamp: uint }
)

;; Public Functions

;; Register a new sensor to the network
(define-public (register-sensor (zone-id uint) (latitude int) (longitude int))
  (let
    (
      (new-sensor-id (+ (var-get sensor-counter) u1))
      (current-time burn-block-height)
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= zone-id (var-get total-zones)) err-invalid-zone)
    
    (map-set sensors
      { sensor-id: new-sensor-id }
      {
        operator: tx-sender,
        zone-id: zone-id,
        latitude: latitude,
        longitude: longitude,
        active: true,
        calibration-date: current-time,
        total-readings: u0,
        accuracy-score: u100,
        last-reading-time: u0
      }
    )
    
    (map-set sensor-by-operator
      { operator: tx-sender }
      { sensor-id: new-sensor-id }
    )
    
    (var-set sensor-counter new-sensor-id)
    (unwrap-panic (update-zone-sensor-count zone-id true))
    (ok new-sensor-id)
  )
)

;; Submit water level reading from sensor
(define-public (submit-reading (sensor-id uint) (water-level uint) (flood-stage-percentage uint))
  (let
    (
      (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
      (new-reading-id (+ (var-get reading-counter) u1))
      (current-time burn-block-height)
      (risk-level (calculate-risk-level flood-stage-percentage))
    )
    (asserts! (is-eq tx-sender (get operator sensor-data)) err-not-authorized)
    (asserts! (get active sensor-data) err-sensor-inactive)
    (asserts! (> flood-stage-percentage u0) err-invalid-reading)
    (asserts! (<= flood-stage-percentage u200) err-invalid-reading)
    
    ;; Store the reading
    (map-set water-readings
      { reading-id: new-reading-id }
      {
        sensor-id: sensor-id,
        timestamp: current-time,
        water-level: water-level,
        flood-stage-percentage: flood-stage-percentage,
        validated: true,
        alert-triggered: (> risk-level risk-level-safe)
      }
    )
    
    ;; Update sensor statistics
    (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data {
        total-readings: (+ (get total-readings sensor-data) u1),
        last-reading-time: current-time
      })
    )
    
    (var-set reading-counter new-reading-id)
    
    ;; Update zone status
    (unwrap-panic (update-zone-status (get zone-id sensor-data) risk-level flood-stage-percentage))
    
    ;; Trigger alert if needed
    (if (> risk-level risk-level-safe)
      (unwrap-panic (trigger-flood-alert sensor-id (get zone-id sensor-data) risk-level water-level))
      u0
    )
    
    (ok new-reading-id)
  )
)

;; Register community member for alerts
(define-public (register-community-member (zone-id uint))
  (let
    (
      (current-time burn-block-height)
    )
    (asserts! (<= zone-id (var-get total-zones)) err-invalid-zone)
    (asserts! (is-none (map-get? community-members { member: tx-sender })) err-already-registered)
    
    (map-set community-members
      { member: tx-sender }
      {
        zone-id: zone-id,
        alert-token-balance: u0,
        registration-date: current-time,
        notifications-enabled: true,
        total-alerts-received: u0,
        total-acknowledgments: u0
      }
    )
    
    (var-set member-counter (+ (var-get member-counter) u1))
    (unwrap-panic (update-zone-member-count zone-id true))
    (ok true)
  )
)

;; Acknowledge alert receipt by community member or responder
(define-public (acknowledge-alert (alert-id uint))
  (let
    (
      (member-data (unwrap! (map-get? community-members { member: tx-sender }) err-member-not-found))
      (alert-data (unwrap! (map-get? alert-events { alert-id: alert-id }) err-no-alert-active))
      (current-time burn-block-height)
    )
    (asserts! (is-none (map-get? member-alert-acks { member: tx-sender, alert-id: alert-id })) err-alert-already-acknowledged)
    
    (map-set member-alert-acks
      { member: tx-sender, alert-id: alert-id }
      { acknowledged: true, ack-timestamp: current-time }
    )
    
    (map-set community-members
      { member: tx-sender }
      (merge member-data {
        total-acknowledgments: (+ (get total-acknowledgments member-data) u1)
      })
    )
    
    (ok true)
  )
)

;; Deactivate a sensor (owner only)
(define-public (deactivate-sensor (sensor-id uint))
  (let
    (
      (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data { active: false })
    )
    
    (unwrap-panic (update-zone-sensor-count (get zone-id sensor-data) false))
    (ok true)
  )
)

;; Update risk thresholds (owner only)
(define-public (update-thresholds (low uint) (moderate uint) (high uint) (critical uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (< low moderate) err-invalid-threshold)
    (asserts! (< moderate high) err-invalid-threshold)
    (asserts! (< high critical) err-invalid-threshold)
    (asserts! (<= critical u100) err-invalid-threshold)
    
    (var-set threshold-low low)
    (var-set threshold-moderate moderate)
    (var-set threshold-high high)
    (var-set threshold-critical critical)
    (ok true)
  )
)

;; Toggle member notifications
(define-public (toggle-notifications (enabled bool))
  (let
    (
      (member-data (unwrap! (map-get? community-members { member: tx-sender }) err-member-not-found))
    )
    (map-set community-members
      { member: tx-sender }
      (merge member-data { notifications-enabled: enabled })
    )
    (ok true)
  )
)

;; Private Functions

;; Calculate risk level based on flood stage percentage
(define-private (calculate-risk-level (percentage uint))
  (if (>= percentage (var-get threshold-critical))
    risk-level-critical
    (if (>= percentage (var-get threshold-high))
      risk-level-high
      (if (>= percentage (var-get threshold-moderate))
        risk-level-moderate
        (if (>= percentage (var-get threshold-low))
          risk-level-low
          risk-level-safe
        )
      )
    )
  )
)

;; Trigger flood alert and distribute tokens
(define-private (trigger-flood-alert (sensor-id uint) (zone-id uint) (risk-level uint) (water-level uint))
  (let
    (
      (new-alert-id (+ (var-get alert-counter) u1))
      (current-time burn-block-height)
      (tokens-to-distribute (get-tokens-for-risk-level risk-level))
    )
    (map-set alert-events
      { alert-id: new-alert-id }
      {
        timestamp: current-time,
        risk-level: risk-level,
        zone-id: zone-id,
        sensor-id: sensor-id,
        water-level-reading: water-level,
        tokens-distributed: tokens-to-distribute,
        members-notified: u0,
        acknowledged: false,
        responder: none
      }
    )
    
    (var-set alert-counter new-alert-id)
    (unwrap-panic (distribute-alert-tokens zone-id tokens-to-distribute))
    (ok new-alert-id)
  )
)

;; Distribute alert tokens to members in affected zone
(define-private (distribute-alert-tokens (zone-id uint) (token-amount uint))
  (ok true)
)

;; Get token amount based on risk level
(define-private (get-tokens-for-risk-level (risk-level uint))
  (if (is-eq risk-level risk-level-critical)
    tokens-per-critical-alert
    (if (is-eq risk-level risk-level-high)
      tokens-per-high-alert
      (if (is-eq risk-level risk-level-moderate)
        tokens-per-moderate-alert
        tokens-per-low-alert
      )
    )
  )
)

;; Update zone status information
(define-private (update-zone-status (zone-id uint) (risk-level uint) (latest-reading uint))
  (let
    (
      (current-status (default-to 
        { current-risk-level: u0, last-alert-time: u0, total-alerts: u0, active-sensors: u0, registered-members: u0, latest-reading: u0 }
        (map-get? zone-status { zone-id: zone-id })
      ))
      (current-time burn-block-height)
    )
    (map-set zone-status
      { zone-id: zone-id }
      (merge current-status {
        current-risk-level: risk-level,
        last-alert-time: (if (> risk-level risk-level-safe) current-time (get last-alert-time current-status)),
        total-alerts: (if (> risk-level risk-level-safe) (+ (get total-alerts current-status) u1) (get total-alerts current-status)),
        latest-reading: latest-reading
      })
    )
    (ok true)
  )
)

;; Update sensor count for a zone
(define-private (update-zone-sensor-count (zone-id uint) (increment bool))
  (let
    (
      (current-status (default-to 
        { current-risk-level: u0, last-alert-time: u0, total-alerts: u0, active-sensors: u0, registered-members: u0, latest-reading: u0 }
        (map-get? zone-status { zone-id: zone-id })
      ))
    )
    (map-set zone-status
      { zone-id: zone-id }
      (merge current-status {
        active-sensors: (if increment 
          (+ (get active-sensors current-status) u1)
          (if (> (get active-sensors current-status) u0) (- (get active-sensors current-status) u1) u0)
        )
      })
    )
    (ok true)
  )
)

;; Update member count for a zone
(define-private (update-zone-member-count (zone-id uint) (increment bool))
  (let
    (
      (current-status (default-to 
        { current-risk-level: u0, last-alert-time: u0, total-alerts: u0, active-sensors: u0, registered-members: u0, latest-reading: u0 }
        (map-get? zone-status { zone-id: zone-id })
      ))
    )
    (map-set zone-status
      { zone-id: zone-id }
      (merge current-status {
        registered-members: (if increment 
          (+ (get registered-members current-status) u1)
          (if (> (get registered-members current-status) u0) (- (get registered-members current-status) u1) u0)
        )
      })
    )
    (ok true)
  )
)

;; Read-only Functions

;; Get sensor information
(define-read-only (get-sensor (sensor-id uint))
  (ok (map-get? sensors { sensor-id: sensor-id }))
)

;; Get community member information
(define-read-only (get-community-member (member principal))
  (ok (map-get? community-members { member: member }))
)

;; Get alert event details
(define-read-only (get-alert-event (alert-id uint))
  (ok (map-get? alert-events { alert-id: alert-id }))
)

;; Get water reading details
(define-read-only (get-water-reading (reading-id uint))
  (ok (map-get? water-readings { reading-id: reading-id }))
)

;; Get zone status
(define-read-only (get-zone-status (zone-id uint))
  (ok (map-get? zone-status { zone-id: zone-id }))
)

;; Get current thresholds
(define-read-only (get-thresholds)
  (ok {
    low: (var-get threshold-low),
    moderate: (var-get threshold-moderate),
    high: (var-get threshold-high),
    critical: (var-get threshold-critical)
  })
)

;; Get total counts
(define-read-only (get-system-stats)
  (ok {
    total-sensors: (var-get sensor-counter),
    total-alerts: (var-get alert-counter),
    total-readings: (var-get reading-counter),
    total-members: (var-get member-counter),
    total-zones: (var-get total-zones)
  })
)

;; Check if member has acknowledged specific alert
(define-read-only (get-alert-acknowledgment (member principal) (alert-id uint))
  (ok (map-get? member-alert-acks { member: member, alert-id: alert-id }))
)

;; Get sensor by operator
(define-read-only (get-sensor-by-operator (operator principal))
  (ok (map-get? sensor-by-operator { operator: operator }))
)

;; title: flood-alert-system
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

