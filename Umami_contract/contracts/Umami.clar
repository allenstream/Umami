;; Umami - Culinary IP Vault
;; Recipe ownership, commercial licensing, and attribution for chefs
;; who want credit beyond the plate.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-RECIPE-NOT-FOUND      (err u101))
(define-constant ERR-RECIPE-EXISTS         (err u102))
(define-constant ERR-LICENSE-NOT-FOUND     (err u103))
(define-constant ERR-LICENSE-EXISTS        (err u104))
(define-constant ERR-LICENSE-EXPIRED       (err u105))
(define-constant ERR-LICENSE-NOT-ACTIVE    (err u106))
(define-constant ERR-INVALID-FEE           (err u107))
(define-constant ERR-INSUFFICIENT-PAYMENT  (err u108))
(define-constant ERR-INVALID-DURATION      (err u109))
(define-constant ERR-ALREADY-ATTRIBUTED    (err u110))
(define-constant ERR-SELF-LICENSE          (err u111))
(define-constant ERR-INVALID-ROYALTY       (err u112))
(define-constant ERR-TRANSFER-FAILED       (err u113))
(define-constant ERR-RECIPE-PAUSED         (err u114))
(define-constant ERR-INVALID-STRING        (err u115))

;; Max royalty basis points (50% = 5000 bps)
(define-constant MAX-ROYALTY-BPS u5000)
;; Platform fee basis points (2.5% = 250 bps)
(define-constant PLATFORM-FEE-BPS u250)
(define-constant BPS-DENOMINATOR u10000)

;; ============================================================
;; Data Variables
;; ============================================================

(define-data-var recipe-nonce uint u0)
(define-data-var license-nonce uint u0)
(define-data-var platform-treasury principal CONTRACT-OWNER)
(define-data-var platform-fee-bps uint PLATFORM-FEE-BPS)

;; ============================================================
;; Data Maps
;; ============================================================

;; Core recipe registry
(define-map recipes
  { recipe-id: uint }
  {
    owner:          principal,
    title:          (string-ascii 128),
    description:    (string-ascii 512),
    cuisine-tag:    (string-ascii 64),
    content-hash:   (buff 32),      ;; SHA-256 of the full recipe document
    royalty-bps:    uint,           ;; basis points charged on commercial licenses
    is-paused:      bool,           ;; owner can pause new licenses
    registered-at:  uint,           ;; stacks-block-height at registration
    updated-at:     uint
  }
)

;; Secondary index: owner -> list of recipe-ids (up to 500 per chef)
(define-map chef-recipes
  { chef: principal }
  { ids: (list 500 uint) }
)

;; License records
(define-map licenses
  { license-id: uint }
  {
    recipe-id:     uint,
    licensee:      principal,
    license-type:  (string-ascii 32),  ;; "personal" | "commercial" | "exclusive"
    fee-paid:      uint,               ;; uSTX paid
    granted-at:    uint,
    expires-at:    uint,               ;; 0 = perpetual
    is-active:     bool,
    usage-note:    (string-ascii 256)  ;; optional context from licensee
  }
)

;; Quick lookup: (recipe-id, licensee) -> license-id
(define-map recipe-licensee-index
  { recipe-id: uint, licensee: principal }
  { license-id: uint }
)

;; Attribution log - immutable credit trail
(define-map attributions
  { recipe-id: uint, attributed-to: principal }
  {
    attributed-by: principal,
    note:          (string-ascii 256),
    block-height:  uint
  }
)

;; Revenue tracking per recipe
(define-map recipe-revenue
  { recipe-id: uint }
  { total-earned: uint, license-count: uint }
)

;; ============================================================
;; Private Helpers
;; ============================================================

(define-private (is-recipe-owner (recipe-id uint) (caller principal))
  (match (map-get? recipes { recipe-id: recipe-id })
    recipe (is-eq (get owner recipe) caller)
    false
  )
)

(define-private (compute-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-bps)) BPS-DENOMINATOR)
)

(define-private (compute-royalty (amount uint) (royalty-bps uint))
  (/ (* amount royalty-bps) BPS-DENOMINATOR)
)

(define-private (append-recipe-id (current-ids (list 500 uint)) (new-id uint))
  (unwrap-panic (as-max-len? (append current-ids new-id) u500))
)

;; ============================================================
;; Read-Only Functions
;; ============================================================

(define-read-only (get-recipe (recipe-id uint))
  (map-get? recipes { recipe-id: recipe-id })
)

(define-read-only (get-license (license-id uint))
  (map-get? licenses { license-id: license-id })
)

(define-read-only (get-license-by-recipe-licensee (recipe-id uint) (licensee principal))
  (match (map-get? recipe-licensee-index { recipe-id: recipe-id, licensee: licensee })
    idx (map-get? licenses { license-id: (get license-id idx) })
    none
  )
)

(define-read-only (get-chef-recipes (chef principal))
  (default-to { ids: (list) } (map-get? chef-recipes { chef: chef }))
)

(define-read-only (get-recipe-revenue (recipe-id uint))
  (default-to { total-earned: u0, license-count: u0 }
    (map-get? recipe-revenue { recipe-id: recipe-id }))
)

(define-read-only (get-attribution (recipe-id uint) (attributed-to principal))
  (map-get? attributions { recipe-id: recipe-id, attributed-to: attributed-to })
)

(define-read-only (is-license-valid (license-id uint))
  (match (map-get? licenses { license-id: license-id })
    lic
      (and
        (get is-active lic)
        (or
          (is-eq (get expires-at lic) u0)
          (< stacks-block-height (get expires-at lic))
        )
      )
    false
  )
)

(define-read-only (get-next-recipe-id)
  (var-get recipe-nonce)
)

(define-read-only (get-next-license-id)
  (var-get license-nonce)
)

(define-read-only (get-platform-info)
  {
    treasury:      (var-get platform-treasury),
    fee-bps:       (var-get platform-fee-bps),
    recipe-count:  (var-get recipe-nonce),
    license-count: (var-get license-nonce)
  }
)

;; ============================================================
;; Public Functions - Recipe Management
;; ============================================================

;; Register a new recipe and claim ownership
(define-public (register-recipe
    (title        (string-ascii 128))
    (description  (string-ascii 512))
    (cuisine-tag  (string-ascii 64))
    (content-hash (buff 32))
    (royalty-bps  uint))
  (let
    (
      (recipe-id  (var-get recipe-nonce))
      (caller     tx-sender)
      (now        stacks-block-height)
      (chef-data  (default-to { ids: (list) } (map-get? chef-recipes { chef: caller })))
    )
    (asserts! (<= royalty-bps MAX-ROYALTY-BPS) ERR-INVALID-ROYALTY)
    (asserts! (> (len title) u0) ERR-INVALID-STRING)

    ;; Write recipe record
    (map-set recipes { recipe-id: recipe-id }
      {
        owner:         caller,
        title:         title,
        description:   description,
        cuisine-tag:   cuisine-tag,
        content-hash:  content-hash,
        royalty-bps:   royalty-bps,
        is-paused:     false,
        registered-at: now,
        updated-at:    now
      }
    )

    ;; Update chef index
    (map-set chef-recipes { chef: caller }
      { ids: (append-recipe-id (get ids chef-data) recipe-id) }
    )

    ;; Initialize revenue tracker
    (map-set recipe-revenue { recipe-id: recipe-id }
      { total-earned: u0, license-count: u0 }
    )

    ;; Advance nonce
    (var-set recipe-nonce (+ recipe-id u1))

    (ok recipe-id)
  )
)

;; Update mutable recipe metadata (owner only)
(define-public (update-recipe-metadata
    (recipe-id   uint)
    (description (string-ascii 512))
    (cuisine-tag (string-ascii 64))
    (royalty-bps uint))
  (let
    (
      (recipe (unwrap! (map-get? recipes { recipe-id: recipe-id }) ERR-RECIPE-NOT-FOUND))
    )
    (asserts! (is-eq (get owner recipe) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (<= royalty-bps MAX-ROYALTY-BPS) ERR-INVALID-ROYALTY)

    (map-set recipes { recipe-id: recipe-id }
      (merge recipe
        {
          description:  description,
          cuisine-tag:  cuisine-tag,
          royalty-bps:  royalty-bps,
          updated-at:   stacks-block-height
        }
      )
    )
    (ok true)
  )
)

;; Update the content hash when a recipe revision is published
(define-public (update-recipe-content
    (recipe-id    uint)
    (content-hash (buff 32)))
  (let
    (
      (recipe (unwrap! (map-get? recipes { recipe-id: recipe-id }) ERR-RECIPE-NOT-FOUND))
    )
    (asserts! (is-eq (get owner recipe) tx-sender) ERR-NOT-AUTHORIZED)

    (map-set recipes { recipe-id: recipe-id }
      (merge recipe
        {
          content-hash: content-hash,
          updated-at:   stacks-block-height
        }
      )
    )
    (ok true)
  )
)

;; Toggle licensing pause (owner only)
(define-public (set-recipe-paused (recipe-id uint) (paused bool))
  (let
    (
      (recipe (unwrap! (map-get? recipes { recipe-id: recipe-id }) ERR-RECIPE-NOT-FOUND))
    )
    (asserts! (is-eq (get owner recipe) tx-sender) ERR-NOT-AUTHORIZED)
    (map-set recipes { recipe-id: recipe-id }
      (merge recipe { is-paused: paused, updated-at: stacks-block-height })
    )
    (ok true)
  )
)

;; Transfer recipe ownership to a new principal
(define-public (transfer-recipe (recipe-id uint) (new-owner principal))
  (let
    (
      (recipe    (unwrap! (map-get? recipes { recipe-id: recipe-id }) ERR-RECIPE-NOT-FOUND))
      (old-owner (get owner recipe))
      (new-chef  (default-to { ids: (list) } (map-get? chef-recipes { chef: new-owner })))
    )
    (asserts! (is-eq old-owner tx-sender) ERR-NOT-AUTHORIZED)

    ;; Update recipe owner
    (map-set recipes { recipe-id: recipe-id }
      (merge recipe { owner: new-owner, updated-at: stacks-block-height })
    )

    ;; Add recipe to new owner index
    (map-set chef-recipes { chef: new-owner }
      { ids: (append-recipe-id (get ids new-chef) recipe-id) }
    )

    (ok true)
  )
)

;; ============================================================
;; Public Functions - Licensing
;; ============================================================

;; Acquire a license for a recipe by paying the required fee.
;; duration-blocks = 0 means perpetual (never expires).
(define-public (acquire-license
    (recipe-id       uint)
    (license-type    (string-ascii 32))
    (duration-blocks uint)
    (usage-note      (string-ascii 256))
    (fee-amount      uint))
  (let
    (
      (recipe      (unwrap! (map-get? recipes { recipe-id: recipe-id }) ERR-RECIPE-NOT-FOUND))
      (caller      tx-sender)
      (license-id  (var-get license-nonce))
      (now         stacks-block-height)
      (owner       (get owner recipe))
      (royalty-bps (get royalty-bps recipe))
      (min-fee     (compute-royalty fee-amount royalty-bps))
      (plat-fee    (compute-platform-fee fee-amount))
      (owner-share (- fee-amount plat-fee))
      (expires-at  (if (is-eq duration-blocks u0)
                     u0
                     (+ now duration-blocks)))
      (revenue     (get-recipe-revenue recipe-id))
    )
    (asserts! (not (is-eq caller owner)) ERR-SELF-LICENSE)
    (asserts! (not (get is-paused recipe)) ERR-RECIPE-PAUSED)
    (asserts! (is-none (map-get? recipe-licensee-index { recipe-id: recipe-id, licensee: caller }))
              ERR-LICENSE-EXISTS)
    (asserts! (> (len license-type) u0) ERR-INVALID-STRING)
    (asserts! (>= fee-amount min-fee) ERR-INSUFFICIENT-PAYMENT)

    ;; Collect platform fee
    (if (> plat-fee u0)
      (try! (stx-transfer? plat-fee caller (var-get platform-treasury)))
      true
    )

    ;; Pay recipe owner
    (if (> owner-share u0)
      (try! (stx-transfer? owner-share caller owner))
      true
    )

    ;; Write license
    (map-set licenses { license-id: license-id }
      {
        recipe-id:    recipe-id,
        licensee:     caller,
        license-type: license-type,
        fee-paid:     fee-amount,
        granted-at:   now,
        expires-at:   expires-at,
        is-active:    true,
        usage-note:   usage-note
      }
    )

    ;; Index for quick lookup
    (map-set recipe-licensee-index { recipe-id: recipe-id, licensee: caller }
      { license-id: license-id }
    )

    ;; Update revenue stats
    (map-set recipe-revenue { recipe-id: recipe-id }
      {
        total-earned:  (+ (get total-earned revenue) owner-share),
        license-count: (+ (get license-count revenue) u1)
      }
    )

    ;; Advance nonce
    (var-set license-nonce (+ license-id u1))

    (ok license-id)
  )
)

;; Owner can revoke a license (e.g. terms violation)
(define-public (revoke-license (license-id uint))
  (let
    (
      (lic    (unwrap! (map-get? licenses { license-id: license-id }) ERR-LICENSE-NOT-FOUND))
      (recipe (unwrap! (map-get? recipes { recipe-id: (get recipe-id lic) }) ERR-RECIPE-NOT-FOUND))
    )
    (asserts! (is-eq (get owner recipe) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active lic) ERR-LICENSE-NOT-ACTIVE)

    (map-set licenses { license-id: license-id }
      (merge lic { is-active: false })
    )
    (ok true)
  )
)

;; Licensee can voluntarily surrender a license
(define-public (surrender-license (license-id uint))
  (let
    (
      (lic (unwrap! (map-get? licenses { license-id: license-id }) ERR-LICENSE-NOT-FOUND))
    )
    (asserts! (is-eq (get licensee lic) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active lic) ERR-LICENSE-NOT-ACTIVE)

    (map-set licenses { license-id: license-id }
      (merge lic { is-active: false })
    )
    (ok true)
  )
)

;; ============================================================
;; Public Functions - Attribution
;; ============================================================

;; A license holder (or owner) can log attribution for a collaborator.
;; This creates a permanent on-chain credit record.
(define-public (record-attribution
    (recipe-id     uint)
    (attributed-to principal)
    (note          (string-ascii 256)))
  (let
    (
      (recipe (unwrap! (map-get? recipes { recipe-id: recipe-id }) ERR-RECIPE-NOT-FOUND))
      (caller tx-sender)
    )
    ;; Only owner or a valid licensee may attribute credit
    (asserts!
      (or
        (is-eq (get owner recipe) caller)
        (is-some (map-get? recipe-licensee-index { recipe-id: recipe-id, licensee: caller }))
      )
      ERR-NOT-AUTHORIZED
    )
    (asserts!
      (is-none (map-get? attributions { recipe-id: recipe-id, attributed-to: attributed-to }))
      ERR-ALREADY-ATTRIBUTED
    )

    (map-set attributions
      { recipe-id: recipe-id, attributed-to: attributed-to }
      {
        attributed-by: caller,
        note:          note,
        block-height:  stacks-block-height
      }
    )
    (ok true)
  )
)

;; ============================================================
;; Public Functions - Platform Administration
;; ============================================================

(define-public (set-platform-treasury (new-treasury principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set platform-treasury new-treasury)
    (ok true)
  )
)

(define-public (set-platform-fee-bps (new-fee-bps uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    ;; Platform fee capped at 10% (1000 bps)
    (asserts! (<= new-fee-bps u1000) ERR-INVALID-FEE)
    (var-set platform-fee-bps new-fee-bps)
    (ok true)
  )
)
