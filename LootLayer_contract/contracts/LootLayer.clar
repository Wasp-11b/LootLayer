;; LootLayer - Synthetic Asset Contract for Gaming Economy Index Tracking
;; Tracks a basket of in-game asset prices and mints synthetic index tokens

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-OWNER (err u100))
(define-constant ERR-NOT-AUTHORIZED (err u101))
(define-constant ERR-PAUSED (err u102))
(define-constant ERR-INVALID-AMOUNT (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE (err u104))
(define-constant ERR-INSUFFICIENT-COLLATERAL (err u105))
(define-constant ERR-ASSET-NOT-FOUND (err u106))
(define-constant ERR-ASSET-ALREADY-EXISTS (err u107))
(define-constant ERR-INVALID-PRICE (err u108))
(define-constant ERR-INVALID-WEIGHT (err u109))
(define-constant ERR-WEIGHTS-NOT-100 (err u110))
(define-constant ERR-MAX-ASSETS-REACHED (err u111))
(define-constant ERR-BELOW-MIN-COLLATERAL (err u112))
(define-constant ERR-ORACLE-STALE (err u113))
(define-constant ERR-POSITION-NOT-FOUND (err u114))
(define-constant ERR-LIQUIDATION-NOT-ALLOWED (err u115))
(define-constant ERR-ZERO-INDEX-SUPPLY (err u116))
(define-constant ERR-TRANSFER-FAILED (err u117))

;; Collateral ratio thresholds (in basis points, 10000 = 100%)
(define-constant MIN-COLLATERAL-RATIO u15000)   ;; 150%
(define-constant LIQUIDATION-RATIO u12000)       ;; 120%
(define-constant LIQUIDATION-BONUS u500)         ;; 5% bonus for liquidators
(define-constant MAX-ASSETS u10)
(define-constant PRECISION u1000000)             ;; 6 decimal places
(define-constant ORACLE-FRESHNESS-BLOCKS u144)   ;; ~24 hours at 10 min/block
(define-constant MINT-FEE-BPS u30)               ;; 0.30% mint fee
(define-constant REDEEM-FEE-BPS u30)             ;; 0.30% redeem fee
(define-constant FEE-DENOMINATOR u10000)

;; ============================================================
;; Data Variables
;; ============================================================

(define-data-var contract-paused bool false)
(define-data-var index-name (string-ascii 32) "LootLayer Gaming Index")
(define-data-var index-symbol (string-ascii 8) "LLGI")
(define-data-var total-index-supply uint u0)
(define-data-var asset-count uint u0)
(define-data-var total-collateral-locked uint u0)
(define-data-var accumulated-fees uint u0)
(define-data-var index-base-value uint u1000000)  ;; base index value = 1.0 (scaled by PRECISION)
(define-data-var next-position-id uint u1)

;; ============================================================
;; Data Maps
;; ============================================================

;; Index token balances
(define-map index-balances
  principal
  uint
)

;; Spending allowances
(define-map index-allowances
  { owner: principal, spender: principal }
  uint
)

;; Tracked gaming assets in the index
(define-map index-assets
  (string-ascii 32)   ;; asset-id, e.g. "GOLD", "SWORD", "GEM"
  {
    name: (string-ascii 64),
    weight-bps: uint,          ;; weight in basis points (sum should = 10000)
    last-price: uint,          ;; last reported price (in uSTX, scaled by PRECISION)
    last-updated-block: uint,
    active: bool,
    price-oracle: principal    ;; authorized price reporter for this asset
  }
)

;; Ordered list of asset IDs for enumeration
(define-map asset-index
  uint          ;; position 0..N-1
  (string-ascii 32)
)

;; Collateral positions: users lock STX to mint index tokens
(define-map collateral-positions
  uint   ;; position-id
  {
    owner: principal,
    collateral-amount: uint,   ;; locked STX (in uSTX)
    minted-tokens: uint,       ;; index tokens minted against this position
    opened-at-block: uint,
    last-activity-block: uint
  }
)

;; Map from owner to their position IDs
(define-map owner-positions
  principal
  (list 20 uint)
)

;; Authorized global price oracles
(define-map authorized-oracles
  principal
  bool
)

;; Price history ring buffer (5 slots per asset for TWAP)
(define-map price-history
  { asset-id: (string-ascii 32), slot: uint }
  { price: uint, block: uint }
)

(define-map price-history-cursor
  (string-ascii 32)
  uint
)

;; ============================================================
;; SIP-010 Fungible Token
;; ============================================================

(define-fungible-token loot-layer-index)

;; ============================================================
;; Read-Only: Token Metadata
;; ============================================================

(define-read-only (get-name)
  (ok (var-get index-name))
)

(define-read-only (get-symbol)
  (ok (var-get index-symbol))
)

(define-read-only (get-decimals)
  (ok u6)
)

(define-read-only (get-total-supply)
  (ok (ft-get-supply loot-layer-index))
)

(define-read-only (get-balance (account principal))
  (ok (ft-get-balance loot-layer-index account))
)

(define-read-only (get-token-uri)
  (ok (some "https://lootlayer.io/metadata/llgi.json"))
)

;; ============================================================
;; Read-Only: Index State
;; ============================================================

(define-read-only (get-index-value)
  (ok (compute-index-value))
)

(define-read-only (get-asset-info (asset-id (string-ascii 32)))
  (match (map-get? index-assets asset-id)
    asset (ok asset)
    ERR-ASSET-NOT-FOUND
  )
)

(define-read-only (get-asset-by-slot (slot uint))
  (match (map-get? asset-index slot)
    asset-id (get-asset-info asset-id)
    ERR-ASSET-NOT-FOUND
  )
)

(define-read-only (get-asset-count)
  (ok (var-get asset-count))
)

(define-read-only (get-position (position-id uint))
  (match (map-get? collateral-positions position-id)
    pos (ok pos)
    ERR-POSITION-NOT-FOUND
  )
)

(define-read-only (get-owner-positions (owner principal))
  (ok (default-to (list) (map-get? owner-positions owner)))
)

(define-read-only (get-collateral-ratio (position-id uint))
  ;; Returns collateral ratio in basis points
  (match (map-get? collateral-positions position-id)
    pos
      (let (
        (collateral (get collateral-amount pos))
        (minted (get minted-tokens pos))
        (index-val (compute-index-value))
        (token-value (/ (* minted index-val) PRECISION))
      )
        (if (is-eq token-value u0)
          (ok u0)
          (ok (/ (* collateral FEE-DENOMINATOR) token-value))
        )
      )
    ERR-POSITION-NOT-FOUND
  )
)

(define-read-only (is-liquidatable (position-id uint))
  (match (get-collateral-ratio position-id)
    ratio (ok (< ratio LIQUIDATION-RATIO))
    err (err err)
  )
)

(define-read-only (get-contract-stats)
  (ok {
    total-supply: (ft-get-supply loot-layer-index),
    total-collateral: (var-get total-collateral-locked),
    accumulated-fees: (var-get accumulated-fees),
    asset-count: (var-get asset-count),
    paused: (var-get contract-paused),
    index-value: (compute-index-value)
  })
)

(define-read-only (get-allowance (owner principal) (spender principal))
  (ok (default-to u0 (map-get? index-allowances { owner: owner, spender: spender })))
)

(define-read-only (get-price-history (asset-id (string-ascii 32)) (slot uint))
  (match (map-get? price-history { asset-id: asset-id, slot: slot })
    entry (ok entry)
    ERR-ASSET-NOT-FOUND
  )
)

(define-read-only (is-oracle-authorized (oracle principal))
  (ok (default-to false (map-get? authorized-oracles oracle)))
)

;; ============================================================
;; Private: Index Value Computation
;; ============================================================

(define-private (compute-index-value)
  ;; Weighted average of active asset prices
  ;; Returns index value scaled by PRECISION
  (let (
    (count (var-get asset-count))
    (base (var-get index-base-value))
  )
    (if (is-eq count u0)
      base
      (let (
        (weighted-sum (fold accumulate-weighted-price
                            (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9)
                            u0))
      )
        (if (is-eq weighted-sum u0)
          base
          weighted-sum
        )
      )
    )
  )
)

(define-private (accumulate-weighted-price (slot uint) (acc uint))
  (match (map-get? asset-index slot)
    asset-id
      (match (map-get? index-assets asset-id)
        asset
          (if (get active asset)
            (+ acc (/ (* (get last-price asset) (get weight-bps asset)) FEE-DENOMINATOR))
            acc
          )
        acc
      )
    acc
  )
)

;; ============================================================
;; Private: Fee Computation
;; ============================================================

(define-private (compute-mint-fee (amount uint))
  (/ (* amount MINT-FEE-BPS) FEE-DENOMINATOR)
)

(define-private (compute-redeem-fee (amount uint))
  (/ (* amount REDEEM-FEE-BPS) FEE-DENOMINATOR)
)

;; ============================================================
;; Private: Position Helpers
;; ============================================================

(define-private (add-position-to-owner (owner principal) (position-id uint))
  (let (
    (current (default-to (list) (map-get? owner-positions owner)))
  )
    (map-set owner-positions owner
      (unwrap-panic (as-max-len? (append current position-id) u20))
    )
  )
)

;; ============================================================
;; Public: SIP-010 Transfer
;; ============================================================

(define-public (transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (ft-transfer? loot-layer-index amount sender recipient))
    (match memo
      m (begin (print m) true)
      true
    )
    (ok true)
  )
)

;; ============================================================
;; Public: Allowance
;; ============================================================

(define-public (approve (spender principal) (amount uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (map-set index-allowances { owner: tx-sender, spender: spender } amount)
    (ok true)
  )
)

(define-public (transfer-from (amount uint) (owner principal) (recipient principal))
  (let (
    (allowance (default-to u0 (map-get? index-allowances { owner: owner, spender: tx-sender })))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (>= allowance amount) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (try! (ft-transfer? loot-layer-index amount owner recipient))
    (map-set index-allowances { owner: owner, spender: tx-sender } (- allowance amount))
    (ok true)
  )
)

;; ============================================================
;; Public: Oracle - Update Asset Price
;; ============================================================

(define-public (update-asset-price (asset-id (string-ascii 32)) (new-price uint))
  (let (
    (asset (unwrap! (map-get? index-assets asset-id) ERR-ASSET-NOT-FOUND))
    (is-global-oracle (default-to false (map-get? authorized-oracles tx-sender)))
    (is-asset-oracle (is-eq tx-sender (get price-oracle asset)))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (or is-global-oracle is-asset-oracle (is-eq tx-sender CONTRACT-OWNER)) ERR-NOT-AUTHORIZED)
    (asserts! (> new-price u0) ERR-INVALID-PRICE)
    ;; Store price in history ring buffer (5 slots)
    (let (
      (cursor (default-to u0 (map-get? price-history-cursor asset-id)))
      (next-cursor (mod (+ cursor u1) u5))
    )
      (map-set price-history
        { asset-id: asset-id, slot: cursor }
        { price: new-price, block: stacks-block-height }
      )
      (map-set price-history-cursor asset-id next-cursor)
    )
    ;; Update the live asset record
    (map-set index-assets asset-id
      (merge asset {
        last-price: new-price,
        last-updated-block: stacks-block-height
      })
    )
    (print { event: "price-updated", asset-id: asset-id, price: new-price, block: stacks-block-height })
    (ok true)
  )
)

;; ============================================================
;; Public: Open Collateral Position and Mint Index Tokens
;; ============================================================

(define-public (open-position (collateral-ustx uint))
  (let (
    (index-val (compute-index-value))
    (position-id (var-get next-position-id))
    ;; Max mintable at MIN-COLLATERAL-RATIO:
    ;;   tokens = (collateral * 10000 * PRECISION) / (index-val * MIN-COLLATERAL-RATIO)
    (max-mintable (/ (* collateral-ustx FEE-DENOMINATOR PRECISION)
                     (* index-val MIN-COLLATERAL-RATIO)))
    (fee (compute-mint-fee max-mintable))
    (tokens-to-mint (- max-mintable fee))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> collateral-ustx u0) ERR-INVALID-AMOUNT)
    (asserts! (> tokens-to-mint u0) ERR-INVALID-AMOUNT)
    (asserts! (> index-val u0) ERR-INVALID-PRICE)
    ;; Transfer STX collateral from sender to contract
    (try! (stx-transfer? collateral-ustx tx-sender (as-contract tx-sender)))
    ;; Mint index tokens to sender (minus fee)
    (try! (ft-mint? loot-layer-index tokens-to-mint tx-sender))
    ;; Mint fee tokens to contract owner
    (if (> fee u0)
      (try! (ft-mint? loot-layer-index fee CONTRACT-OWNER))
      true
    )
    ;; Record position
    (map-set collateral-positions position-id {
      owner: tx-sender,
      collateral-amount: collateral-ustx,
      minted-tokens: tokens-to-mint,
      opened-at-block: stacks-block-height,
      last-activity-block: stacks-block-height
    })
    (add-position-to-owner tx-sender position-id)
    (var-set next-position-id (+ position-id u1))
    (var-set total-collateral-locked (+ (var-get total-collateral-locked) collateral-ustx))
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    (print {
      event: "position-opened",
      position-id: position-id,
      owner: tx-sender,
      collateral: collateral-ustx,
      minted: tokens-to-mint,
      fee: fee,
      index-value: index-val
    })
    (ok { position-id: position-id, minted-tokens: tokens-to-mint, fee: fee })
  )
)

;; ============================================================
;; Public: Add Collateral to Existing Position
;; ============================================================

(define-public (add-collateral (position-id uint) (additional-ustx uint))
  (let (
    (pos (unwrap! (map-get? collateral-positions position-id) ERR-POSITION-NOT-FOUND))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get owner pos)) ERR-NOT-AUTHORIZED)
    (asserts! (> additional-ustx u0) ERR-INVALID-AMOUNT)
    (try! (stx-transfer? additional-ustx tx-sender (as-contract tx-sender)))
    (map-set collateral-positions position-id
      (merge pos {
        collateral-amount: (+ (get collateral-amount pos) additional-ustx),
        last-activity-block: stacks-block-height
      })
    )
    (var-set total-collateral-locked (+ (var-get total-collateral-locked) additional-ustx))
    (print {
      event: "collateral-added",
      position-id: position-id,
      owner: tx-sender,
      added: additional-ustx,
      new-total: (+ (get collateral-amount pos) additional-ustx)
    })
    (ok true)
  )
)

;; ============================================================
;; Public: Mint Additional Tokens Against Existing Position
;; ============================================================

(define-public (mint-from-position (position-id uint) (token-amount uint))
  (let (
    (pos (unwrap! (map-get? collateral-positions position-id) ERR-POSITION-NOT-FOUND))
    (index-val (compute-index-value))
    (new-total-minted (+ (get minted-tokens pos) token-amount))
    ;; Check that the new total minted stays within collateral ratio
    (token-value (/ (* new-total-minted index-val) PRECISION))
    (ratio (if (is-eq token-value u0) u0
               (/ (* (get collateral-amount pos) FEE-DENOMINATOR) token-value)))
    (fee (compute-mint-fee token-amount))
    (net-tokens (- token-amount fee))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get owner pos)) ERR-NOT-AUTHORIZED)
    (asserts! (> token-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> net-tokens u0) ERR-INVALID-AMOUNT)
    (asserts! (>= ratio MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-COLLATERAL)
    (try! (ft-mint? loot-layer-index net-tokens tx-sender))
    (if (> fee u0)
      (try! (ft-mint? loot-layer-index fee CONTRACT-OWNER))
      true
    )
    (map-set collateral-positions position-id
      (merge pos {
        minted-tokens: new-total-minted,
        last-activity-block: stacks-block-height
      })
    )
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    (print {
      event: "tokens-minted",
      position-id: position-id,
      owner: tx-sender,
      minted: net-tokens,
      fee: fee
    })
    (ok { minted: net-tokens, fee: fee })
  )
)

;; ============================================================
;; Public: Close / Partially Close Position (Burn Tokens, Recover Collateral)
;; ============================================================

(define-public (close-position (position-id uint) (tokens-to-burn uint))
  (let (
    (pos (unwrap! (map-get? collateral-positions position-id) ERR-POSITION-NOT-FOUND))
    (minted (get minted-tokens pos))
    (collateral (get collateral-amount pos))
    (burn-amount (if (>= tokens-to-burn minted) minted tokens-to-burn))
    ;; Proportional collateral share for burned tokens
    (collateral-share (/ (* collateral burn-amount) minted))
    (fee (compute-redeem-fee collateral-share))
    (collateral-to-return (- collateral-share fee))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (is-eq tx-sender (get owner pos)) ERR-NOT-AUTHORIZED)
    (asserts! (> tokens-to-burn u0) ERR-INVALID-AMOUNT)
    (asserts! (>= (ft-get-balance loot-layer-index tx-sender) burn-amount) ERR-INSUFFICIENT-BALANCE)
    ;; Burn index tokens
    (try! (ft-burn? loot-layer-index burn-amount tx-sender))
    ;; Return collateral minus fee
    (try! (as-contract (stx-transfer? collateral-to-return tx-sender (get owner pos))))
    ;; Update or remove position
    (if (>= tokens-to-burn minted)
      ;; Full close - remove position
      (map-delete collateral-positions position-id)
      ;; Partial close - update position
      (map-set collateral-positions position-id
        (merge pos {
          minted-tokens: (- minted burn-amount),
          collateral-amount: (- collateral collateral-share),
          last-activity-block: stacks-block-height
        })
      )
    )
    (var-set total-collateral-locked (- (var-get total-collateral-locked) collateral-share))
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    (print {
      event: "position-closed",
      position-id: position-id,
      owner: tx-sender,
      burned: burn-amount,
      collateral-returned: collateral-to-return,
      fee: fee
    })
    (ok { burned: burn-amount, collateral-returned: collateral-to-return, fee: fee })
  )
)

;; ============================================================
;; Public: Liquidate Undercollateralized Position
;; ============================================================

(define-public (liquidate (position-id uint))
  (let (
    (pos (unwrap! (map-get? collateral-positions position-id) ERR-POSITION-NOT-FOUND))
    (index-val (compute-index-value))
    (minted (get minted-tokens pos))
    (collateral (get collateral-amount pos))
    (token-value (/ (* minted index-val) PRECISION))
    (ratio (if (is-eq token-value u0) u0
               (/ (* collateral FEE-DENOMINATOR) token-value)))
    ;; Liquidator receives collateral with bonus (capped at total collateral)
    (gross-reward (/ (* collateral (+ FEE-DENOMINATOR LIQUIDATION-BONUS)) FEE-DENOMINATOR))
    (liquidator-reward (if (> gross-reward collateral) collateral gross-reward))
    (owner-remainder (- collateral liquidator-reward))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (< ratio LIQUIDATION-RATIO) ERR-LIQUIDATION-NOT-ALLOWED)
    (asserts! (>= (ft-get-balance loot-layer-index tx-sender) minted) ERR-INSUFFICIENT-BALANCE)
    ;; Liquidator burns the minted tokens to repay the position's debt
    (try! (ft-burn? loot-layer-index minted tx-sender))
    ;; Liquidator receives collateral + bonus
    (try! (as-contract (stx-transfer? liquidator-reward tx-sender tx-sender)))
    ;; Any remaining collateral goes back to the original position owner
    (if (> owner-remainder u0)
      (try! (as-contract (stx-transfer? owner-remainder tx-sender (get owner pos))))
      true
    )
    (map-delete collateral-positions position-id)
    (var-set total-collateral-locked (- (var-get total-collateral-locked) collateral))
    (print {
      event: "position-liquidated",
      position-id: position-id,
      liquidator: tx-sender,
      owner: (get owner pos),
      burned: minted,
      collateral-seized: liquidator-reward,
      collateral-ratio: ratio
    })
    (ok { burned: minted, collateral-seized: liquidator-reward })
  )
)

;; ============================================================
;; Public: Direct Redeem Index Tokens for Proportional STX
;; ============================================================

(define-public (redeem-tokens (token-amount uint))
  ;; Redeem tokens for a proportional share of total locked collateral
  (let (
    (total-supply (ft-get-supply loot-layer-index))
    (total-col (var-get total-collateral-locked))
    (fee (compute-redeem-fee token-amount))
    (net-tokens (- token-amount fee))
    (collateral-share (if (is-eq total-supply u0)
                          u0
                          (/ (* total-col net-tokens) total-supply)))
  )
    (asserts! (not (var-get contract-paused)) ERR-PAUSED)
    (asserts! (> token-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> total-supply u0) ERR-ZERO-INDEX-SUPPLY)
    (asserts! (>= (ft-get-balance loot-layer-index tx-sender) token-amount) ERR-INSUFFICIENT-BALANCE)
    (asserts! (> collateral-share u0) ERR-INVALID-AMOUNT)
    ;; Burn net tokens
    (try! (ft-burn? loot-layer-index net-tokens tx-sender))
    ;; Transfer fee tokens to owner
    (if (> fee u0)
      (try! (ft-transfer? loot-layer-index fee tx-sender CONTRACT-OWNER))
      true
    )
    ;; Return proportional STX collateral
    (try! (as-contract (stx-transfer? collateral-share tx-sender tx-sender)))
    (var-set total-collateral-locked (- total-col collateral-share))
    (var-set accumulated-fees (+ (var-get accumulated-fees) fee))
    (print {
      event: "tokens-redeemed",
      redeemer: tx-sender,
      burned: net-tokens,
      fee: fee,
      collateral-returned: collateral-share
    })
    (ok { burned: net-tokens, collateral-returned: collateral-share, fee: fee })
  )
)

;; ============================================================
;; Admin: Register New Gaming Asset
;; ============================================================

(define-public (register-asset
  (asset-id (string-ascii 32))
  (asset-name (string-ascii 64))
  (weight-bps uint)
  (initial-price uint)
  (oracle principal))
  (let (
    (count (var-get asset-count))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (is-none (map-get? index-assets asset-id)) ERR-ASSET-ALREADY-EXISTS)
    (asserts! (< count MAX-ASSETS) ERR-MAX-ASSETS-REACHED)
    (asserts! (> weight-bps u0) ERR-INVALID-WEIGHT)
    (asserts! (<= weight-bps FEE-DENOMINATOR) ERR-INVALID-WEIGHT)
    (asserts! (> initial-price u0) ERR-INVALID-PRICE)
    (map-set index-assets asset-id {
      name: asset-name,
      weight-bps: weight-bps,
      last-price: initial-price,
      last-updated-block: stacks-block-height,
      active: true,
      price-oracle: oracle
    })
    (map-set asset-index count asset-id)
    (var-set asset-count (+ count u1))
    (print {
      event: "asset-registered",
      asset-id: asset-id,
      name: asset-name,
      weight-bps: weight-bps,
      initial-price: initial-price,
      oracle: oracle
    })
    (ok true)
  )
)

;; ============================================================
;; Admin: Update Asset Weight
;; ============================================================

(define-public (update-asset-weight (asset-id (string-ascii 32)) (new-weight-bps uint))
  (let (
    (asset (unwrap! (map-get? index-assets asset-id) ERR-ASSET-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> new-weight-bps u0) ERR-INVALID-WEIGHT)
    (asserts! (<= new-weight-bps FEE-DENOMINATOR) ERR-INVALID-WEIGHT)
    (map-set index-assets asset-id
      (merge asset { weight-bps: new-weight-bps })
    )
    (print { event: "asset-weight-updated", asset-id: asset-id, new-weight: new-weight-bps })
    (ok true)
  )
)

;; ============================================================
;; Admin: Deactivate / Reactivate Asset
;; ============================================================

(define-public (deactivate-asset (asset-id (string-ascii 32)))
  (let (
    (asset (unwrap! (map-get? index-assets asset-id) ERR-ASSET-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set index-assets asset-id (merge asset { active: false }))
    (print { event: "asset-deactivated", asset-id: asset-id })
    (ok true)
  )
)

(define-public (reactivate-asset (asset-id (string-ascii 32)))
  (let (
    (asset (unwrap! (map-get? index-assets asset-id) ERR-ASSET-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set index-assets asset-id (merge asset { active: true }))
    (print { event: "asset-reactivated", asset-id: asset-id })
    (ok true)
  )
)

;; ============================================================
;; Admin: Manage Global Authorized Oracles
;; ============================================================

(define-public (add-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set authorized-oracles oracle true)
    (print { event: "oracle-added", oracle: oracle })
    (ok true)
  )
)

(define-public (remove-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set authorized-oracles oracle false)
    (print { event: "oracle-removed", oracle: oracle })
    (ok true)
  )
)

;; ============================================================
;; Admin: Update Per-Asset Oracle
;; ============================================================

(define-public (update-asset-oracle (asset-id (string-ascii 32)) (new-oracle principal))
  (let (
    (asset (unwrap! (map-get? index-assets asset-id) ERR-ASSET-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (map-set index-assets asset-id (merge asset { price-oracle: new-oracle }))
    (print { event: "asset-oracle-updated", asset-id: asset-id, oracle: new-oracle })
    (ok true)
  )
)

;; ============================================================
;; Admin: Pause / Unpause
;; ============================================================

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (var-set contract-paused true)
    (print { event: "contract-paused", block: stacks-block-height })
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (var-set contract-paused false)
    (print { event: "contract-unpaused", block: stacks-block-height })
    (ok true)
  )
)

;; ============================================================
;; Admin: Collect Accumulated Protocol Fees
;; ============================================================

(define-public (collect-fees (recipient principal))
  (let (
    (fees (var-get accumulated-fees))
  )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (asserts! (> fees u0) ERR-INVALID-AMOUNT)
    (var-set accumulated-fees u0)
    (print { event: "fees-collected", recipient: recipient, amount: fees })
    (ok fees)
  )
)
