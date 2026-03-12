# LootLayer

A synthetic asset protocol on Stacks that tracks a basket of in-game asset prices and mints a fungible index token backed by STX collateral.

---

## Overview

LootLayer implements a gaming economy index (ticker: **LLGI**) as a SIP-010 fungible token. Users deposit STX as collateral to mint index tokens whose value is derived from a weighted average of registered in-game asset prices. Prices are pushed on-chain by authorized oracles. Positions that fall below the liquidation threshold can be seized by liquidators in exchange for a collateral bonus.

---

## Features

- **SIP-010 fungible token** — LLGI is a standard Stacks fungible token supporting transfer, allowance, and balance queries
- **Collateralized minting** — Users open positions by locking STX and receive index tokens proportional to collateral at a minimum 150% collateral ratio
- **Weighted index computation** — Index value is the basis-point-weighted average of up to 10 active asset prices
- **Oracle price feeds** — Per-asset oracles and globally authorized oracles can push prices; a 5-slot ring buffer stores price history for TWAP use
- **Liquidation mechanism** — Under-collateralized positions (below 120% ratio) can be liquidated; liquidators receive a 5% collateral bonus
- **Protocol fees** — A 0.30% fee is applied on both mint and redeem operations; fees accumulate and are claimable by the contract owner
- **Partial and full position management** — Users can add collateral, mint additional tokens, or partially close positions
- **Emergency pause** — The contract owner can halt all state-changing operations

---

## Contract Architecture

### Token

| Detail | Value |
|---|---|
| Name | LootLayer Gaming Index |
| Symbol | LLGI |
| Decimals | 6 |
| Standard | SIP-010 |

### Key Parameters

| Parameter | Value | Description |
|---|---|---|
| `MIN-COLLATERAL-RATIO` | 150% (15000 bps) | Minimum collateral ratio to open or expand a position |
| `LIQUIDATION-RATIO` | 120% (12000 bps) | Ratio below which a position is liquidatable |
| `LIQUIDATION-BONUS` | 5% (500 bps) | Extra collateral awarded to liquidators |
| `MINT-FEE-BPS` | 30 bps | 0.30% fee on minted tokens |
| `REDEEM-FEE-BPS` | 30 bps | 0.30% fee on redeemed tokens |
| `MAX-ASSETS` | 10 | Maximum tracked gaming assets in the index |
| `ORACLE-FRESHNESS-BLOCKS` | 144 blocks | ~24 hours; stale price threshold |
| `PRECISION` | 1,000,000 | 6 decimal place scaling factor |

---

## Contract Functions

### SIP-010 Token Functions

#### `get-name`
Returns the index token name.

#### `get-symbol`
Returns the index token symbol.

#### `get-decimals`
Returns `6`.

#### `get-total-supply`
Returns the current total supply of LLGI tokens.

#### `get-balance (account principal)`
Returns the LLGI balance of `account`.

#### `get-token-uri`
Returns the metadata URI for the token.

#### `transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34)))`
Transfers `amount` LLGI from `sender` to `recipient`. Caller must be `sender`. Prints memo if provided.

#### `approve (spender principal) (amount uint)`
Sets `amount` as the LLGI allowance for `spender` to spend on behalf of the caller.

#### `transfer-from (amount uint) (owner principal) (recipient principal)`
Transfers `amount` LLGI from `owner` to `recipient` using the caller's existing allowance.

#### `get-allowance (owner principal) (spender principal)`
Returns the current allowance granted by `owner` to `spender`.

---

### Index State Queries

#### `get-index-value`
Computes and returns the current weighted index value scaled by `PRECISION`.

#### `get-asset-info (asset-id (string-ascii 32))`
Returns the full record for a registered asset: name, weight, last price, last updated block, active status, and oracle principal.

#### `get-asset-by-slot (slot uint)`
Returns asset info by its enumeration slot (0-indexed).

#### `get-asset-count`
Returns the number of registered assets.

#### `get-contract-stats`
Returns a summary tuple: total supply, total locked collateral, accumulated fees, asset count, pause status, and current index value.

#### `get-price-history (asset-id (string-ascii 32)) (slot uint)`
Returns a price history entry `{ price, block }` from the ring buffer for the given asset and slot (0–4).

#### `is-oracle-authorized (oracle principal)`
Returns `true` if `oracle` is in the global authorized oracle map.

---

### Position Queries

#### `get-position (position-id uint)`
Returns the collateral position record: owner, collateral amount, minted tokens, opened block, and last activity block.

#### `get-owner-positions (owner principal)`
Returns the list of position IDs owned by `owner` (up to 20).

#### `get-collateral-ratio (position-id uint)`
Returns the collateral ratio of a position in basis points. A value of `15000` means 150%.

#### `is-liquidatable (position-id uint)`
Returns `true` if the position's collateral ratio is below `LIQUIDATION-RATIO`.

---

### Core User Functions

#### `open-position (collateral-ustx uint)`
Locks `collateral-ustx` uSTX and mints the maximum number of LLGI tokens permitted at the minimum collateral ratio. A 0.30% mint fee is deducted and sent to the contract owner.

**Parameters**
- `collateral-ustx` — Amount of STX to lock (in uSTX)

**Returns** `{ position-id, minted-tokens, fee }`

---

#### `add-collateral (position-id uint) (additional-ustx uint)`
Adds more STX collateral to an existing position, improving its collateral ratio. Caller must be the position owner.

**Parameters**
- `position-id` — ID of the position to top up
- `additional-ustx` — Additional STX to lock (in uSTX)

---

#### `mint-from-position (position-id uint) (token-amount uint)`
Mints additional LLGI tokens against an existing position provided the resulting collateral ratio remains at or above `MIN-COLLATERAL-RATIO`. A 0.30% mint fee is applied.

**Parameters**
- `position-id` — ID of the position
- `token-amount` — Gross token amount to mint (fee deducted from this)

**Returns** `{ minted, fee }`

---

#### `close-position (position-id uint) (tokens-to-burn uint)`
Burns index tokens and returns the proportional share of the position's collateral minus a 0.30% redeem fee. Passing an amount equal to or greater than total minted tokens fully closes the position.

**Parameters**
- `position-id` — ID of the position to close
- `tokens-to-burn` — Number of LLGI tokens to burn (capped at position's minted total)

**Returns** `{ burned, collateral-returned, fee }`

---

#### `redeem-tokens (token-amount uint)`
Burns LLGI tokens directly (not tied to a specific position) in exchange for a proportional share of total locked STX collateral across the protocol. A 0.30% fee is deducted.

**Parameters**
- `token-amount` — LLGI tokens to redeem

**Returns** `{ burned, collateral-returned, fee }`

---

#### `liquidate (position-id uint)`
Liquidates an under-collateralized position (collateral ratio below 120%). The caller must hold at least as many LLGI tokens as the position has minted. Those tokens are burned; the caller receives the position's collateral plus a 5% bonus. Any collateral remainder is returned to the original owner.

**Parameters**
- `position-id` — ID of the position to liquidate

**Returns** `{ burned, collateral-seized }`

---

### Oracle Functions

#### `update-asset-price (asset-id (string-ascii 32)) (new-price uint)`
Updates the live price of a registered asset. Stores the new price in a 5-slot ring buffer for price history. Caller must be the contract owner, a globally authorized oracle, or the asset-specific oracle.

**Parameters**
- `asset-id` — Registered asset identifier (e.g., `"GOLD"`)
- `new-price` — New price in uSTX scaled by `PRECISION`

---

### Admin Functions

All admin functions require `tx-sender` to equal `CONTRACT-OWNER`.

#### `register-asset (asset-id) (asset-name) (weight-bps) (initial-price) (oracle)`
Registers a new gaming asset in the index.

| Parameter | Type | Description |
|---|---|---|
| `asset-id` | `string-ascii 32` | Short identifier, e.g. `"GOLD"` |
| `asset-name` | `string-ascii 64` | Human-readable name |
| `weight-bps` | `uint` | Basis point weight (must be > 0 and <= 10000) |
| `initial-price` | `uint` | Initial price in uSTX scaled by PRECISION |
| `oracle` | `principal` | Authorized price reporter for this asset |

---

#### `update-asset-weight (asset-id (string-ascii 32)) (new-weight-bps uint)`
Updates the basis point weight of a registered asset.

---

#### `deactivate-asset (asset-id (string-ascii 32))`
Marks an asset as inactive; it is excluded from the index value computation.

#### `reactivate-asset (asset-id (string-ascii 32))`
Marks a previously deactivated asset as active.

---

#### `add-oracle (oracle principal)`
Adds a principal to the global authorized oracle set.

#### `remove-oracle (oracle principal)`
Removes a principal from the global authorized oracle set.

---

#### `update-asset-oracle (asset-id (string-ascii 32)) (new-oracle principal)`
Replaces the per-asset oracle for a registered asset.

---

#### `pause-contract`
Halts all state-changing operations. Read-only functions remain accessible.

#### `unpause-contract`
Resumes normal contract operation.

---

#### `collect-fees (recipient principal)`
Resets the accumulated fee counter to zero and emits a print event with the total collected. Actual token balances accumulate with `CONTRACT-OWNER`; this function records the accounting reset.

**Returns** The accumulated fee amount at time of collection.

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | `ERR-NOT-OWNER` | Caller is not the contract owner |
| u101 | `ERR-NOT-AUTHORIZED` | Caller is not authorized for this action |
| u102 | `ERR-PAUSED` | Contract is paused |
| u103 | `ERR-INVALID-AMOUNT` | Amount is zero or otherwise invalid |
| u104 | `ERR-INSUFFICIENT-BALANCE` | Caller lacks sufficient token balance |
| u105 | `ERR-INSUFFICIENT-COLLATERAL` | Collateral is insufficient |
| u106 | `ERR-ASSET-NOT-FOUND` | Asset ID is not registered |
| u107 | `ERR-ASSET-ALREADY-EXISTS` | Asset ID is already registered |
| u108 | `ERR-INVALID-PRICE` | Price is zero or invalid |
| u109 | `ERR-INVALID-WEIGHT` | Weight is zero, negative, or exceeds 10000 |
| u110 | `ERR-WEIGHTS-NOT-100` | Asset weights do not sum to 10000 |
| u111 | `ERR-MAX-ASSETS-REACHED` | 10-asset limit has been reached |
| u112 | `ERR-BELOW-MIN-COLLATERAL` | Operation would drop ratio below 150% |
| u113 | `ERR-ORACLE-STALE` | Price data exceeds freshness threshold |
| u114 | `ERR-POSITION-NOT-FOUND` | Position ID does not exist |
| u115 | `ERR-LIQUIDATION-NOT-ALLOWED` | Position is not under the liquidation threshold |
| u116 | `ERR-ZERO-INDEX-SUPPLY` | Total supply is zero; redemption impossible |
| u117 | `ERR-TRANSFER-FAILED` | STX or token transfer failed |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org/) 18+ (for Clarinet JS SDK tests, optional)

### Setup

```bash
# Install Clarinet via Homebrew
brew install clarinet

# Clone the repository
git clone https://github.com/your-org/lootlayer.git
cd lootlayer

# Verify the project structure
clarinet check
```

### Running Tests

```bash
clarinet test
```

### Local Console

```bash
clarinet console
```

---

## Deployment

### Testnet

1. Configure your deployer account in `settings/Testnet.toml` with a funded Stacks testnet address.

2. Deploy using the Clarinet deploy command:

```bash
clarinet deployments apply --devnet
```

Or deploy directly to testnet via the Hiro Platform or the Stacks CLI:

```bash
stx deploy_contract lootlayer.clar lootlayer \
  --testnet \
  --fee 2000 \
  -t https://stacks-node-api.testnet.stacks.co
```

### Mainnet

1. Ensure the deployer wallet holds sufficient STX to cover the deployment fee.

2. Review all constants — particularly `CONTRACT-OWNER`, `MIN-COLLATERAL-RATIO`, and `LIQUIDATION-RATIO` — before deploying.

3. Deploy:

```bash
stx deploy_contract lootlayer.clar lootlayer \
  --mainnet \
  --fee 10000
```

4. After deployment, register at least one asset and authorize at least one oracle before accepting user positions:

```clarity
(contract-call? .lootlayer register-asset "GOLD" "In-Game Gold" u5000 u1000000 'SP...)
(contract-call? .lootlayer add-oracle 'SP...)
```

---

## Security Considerations

- **Centralized owner**: All admin functions are gated to a single `CONTRACT-OWNER` set at deploy time. Use a multisig contract as the owner in production.
- **Oracle trust**: Price integrity depends entirely on authorized oracles. Compromised oracles can manipulate the index value and trigger unjust liquidations.
- **Weight sum not enforced on-chain**: The contract does not require asset weights to sum to exactly 10000 bps. Ensure weights are correct off-chain before registration.
- **Position list cap**: Each owner is limited to 20 open positions. Plan position management accordingly.
- **No re-entrancy guards**: Clarity's post-conditions and execution model mitigate re-entrancy, but all STX transfers should be audited for correctness before mainnet deployment.

---

## License

MIT