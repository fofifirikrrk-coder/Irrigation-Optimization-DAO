;; Sensor Oracle Contract
;; Provides soil moisture and evapotranspiration data feeds for irrigation optimization

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized (err u101))
(define-constant err-invalid-sensor (err u102))
(define-constant err-invalid-reading (err u103))
(define-constant err-stale-data (err u104))
(define-constant err-already-exists (err u105))

;; Data Variables
(define-data-var data-freshness-threshold uint u3600) ;; 1 hour in seconds
(define-data-var next-sensor-id uint u1)
(define-data-var oracle-fee uint u10) ;; Fee in STX for data submission

;; Data Maps
(define-map authorized-oracles principal bool)

(define-map sensors 
  { sensor-id: uint }
  {
    owner: principal,
    location: (string-ascii 64),
    sensor-type: (string-ascii 32),
    active: bool,
    installation-height: uint
  }
)

(define-map moisture-readings
  { sensor-id: uint, reading-id: uint }
  {
    moisture-level: uint,
    timestamp: uint,
    oracle: principal,
    verified: bool
  }
)

(define-map evapotranspiration-data
  { sensor-id: uint, date-key: uint }
  {
    et0-rate: uint,
    temperature: uint,
    humidity: uint,
    wind-speed: uint,
    solar-radiation: uint,
    timestamp: uint,
    oracle: principal
  }
)

(define-map sensor-reading-count { sensor-id: uint } { count: uint })
(define-map latest-moisture-reading { sensor-id: uint } { reading-id: uint })
(define-map oracle-submissions principal uint)

;; Authorization Functions
(define-public (add-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-oracles oracle true))
  )
)

(define-public (remove-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set authorized-oracles oracle false))
  )
)

(define-read-only (is-authorized-oracle (oracle principal))
  (default-to false (map-get? authorized-oracles oracle))
)

;; Sensor Management Functions
(define-public (register-sensor (location (string-ascii 64)) (sensor-type (string-ascii 32)) (installation-height uint))
  (let
    (
      (sensor-id (var-get next-sensor-id))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (map-set sensors
      { sensor-id: sensor-id }
      {
        owner: tx-sender,
        location: location,
        sensor-type: sensor-type,
        active: true,
        installation-height: installation-height
      }
    )
    (map-set sensor-reading-count { sensor-id: sensor-id } { count: u0 })
    (var-set next-sensor-id (+ sensor-id u1))
    (ok sensor-id)
  )
)

(define-public (deactivate-sensor (sensor-id uint))
  (let
    (
      (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-invalid-sensor))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get owner sensor-data))) err-unauthorized)
    (ok (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data { active: false })
    ))
  )
)

(define-public (activate-sensor (sensor-id uint))
  (let
    (
      (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-invalid-sensor))
    )
    (asserts! (or (is-eq tx-sender contract-owner) (is-eq tx-sender (get owner sensor-data))) err-unauthorized)
    (ok (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor-data { active: true })
    ))
  )
)

;; Data Submission Functions
(define-public (submit-moisture-reading (sensor-id uint) (moisture-level uint) (timestamp uint))
  (let
    (
      (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-invalid-sensor))
      (reading-count (default-to { count: u0 } (map-get? sensor-reading-count { sensor-id: sensor-id })))
      (new-reading-id (+ (get count reading-count) u1))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (asserts! (get active sensor-data) err-invalid-sensor)
    (asserts! (<= moisture-level u100) err-invalid-reading)
    (asserts! (> timestamp u0) err-invalid-reading)
    
    (map-set moisture-readings
      { sensor-id: sensor-id, reading-id: new-reading-id }
      {
        moisture-level: moisture-level,
        timestamp: timestamp,
        oracle: tx-sender,
        verified: false
      }
    )
    (map-set sensor-reading-count { sensor-id: sensor-id } { count: new-reading-id })
    (map-set latest-moisture-reading { sensor-id: sensor-id } { reading-id: new-reading-id })
    
    ;; Track oracle submissions
    (map-set oracle-submissions tx-sender 
      (+ (default-to u0 (map-get? oracle-submissions tx-sender)) u1)
    )
    (ok new-reading-id)
  )
)

(define-public (submit-et0-data 
  (sensor-id uint)
  (date-key uint)
  (et0-rate uint)
  (temperature uint)
  (humidity uint)
  (wind-speed uint)
  (solar-radiation uint)
  (timestamp uint)
)
  (let
    (
      (sensor-data (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-invalid-sensor))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized)
    (asserts! (get active sensor-data) err-invalid-sensor)
    (asserts! (<= humidity u100) err-invalid-reading)
    
    (map-set evapotranspiration-data
      { sensor-id: sensor-id, date-key: date-key }
      {
        et0-rate: et0-rate,
        temperature: temperature,
        humidity: humidity,
        wind-speed: wind-speed,
        solar-radiation: solar-radiation,
        timestamp: timestamp,
        oracle: tx-sender
      }
    )
    (ok true)
  )
)

;; Query Functions
(define-read-only (get-sensor-info (sensor-id uint))
  (map-get? sensors { sensor-id: sensor-id })
)

(define-read-only (get-moisture-reading (sensor-id uint) (reading-id uint))
  (map-get? moisture-readings { sensor-id: sensor-id, reading-id: reading-id })
)

(define-read-only (get-latest-moisture (sensor-id uint))
  (match (map-get? latest-moisture-reading { sensor-id: sensor-id })
    latest-data (map-get? moisture-readings { sensor-id: sensor-id, reading-id: (get reading-id latest-data) })
    none
  )
)

(define-read-only (get-et0-data (sensor-id uint) (date-key uint))
  (map-get? evapotranspiration-data { sensor-id: sensor-id, date-key: date-key })
)

(define-read-only (get-reading-count (sensor-id uint))
  (default-to { count: u0 } (map-get? sensor-reading-count { sensor-id: sensor-id }))
)

(define-read-only (get-oracle-submission-count (oracle principal))
  (default-to u0 (map-get? oracle-submissions oracle))
)

(define-read-only (is-data-fresh (sensor-id uint) (current-time uint))
  (match (get-latest-moisture sensor-id)
    reading-data 
      (let
        (
          (reading-time (get timestamp reading-data))
          (time-diff (- current-time reading-time))
        )
        (<= time-diff (var-get data-freshness-threshold))
      )
    false
  )
)

;; Admin Functions
(define-public (set-freshness-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set data-freshness-threshold new-threshold))
  )
)

(define-public (set-oracle-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set oracle-fee new-fee))
  )
)

;; Initialize contract owner as first oracle
(map-set authorized-oracles contract-owner true)

;; title: sensor-oracle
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

