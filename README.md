# Umami - Culinary IP Vault

A Stacks blockchain smart contract for recipe ownership, commercial licensing, and on-chain attribution. Umami gives chefs and culinary creators a permanent, trustless record of their intellectual property — with built-in monetization and credit that lives beyond any single platform.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Contract Architecture](#contract-architecture)
  - [Constants](#constants)
  - [Data Structures](#data-structures)
- [Contract Functions](#contract-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Recipe Management](#recipe-management)
  - [Licensing](#licensing)
  - [Attribution](#attribution)
  - [Platform Administration](#platform-administration)
- [Error Reference](#error-reference)
- [Fee Model](#fee-model)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

Umami is a Clarity smart contract deployed on the Stacks blockchain that functions as a culinary intellectual property vault. It allows chefs and recipe authors to:

- Register recipes on-chain with a content hash anchoring the full document
- Set royalty rates and collect fees automatically when licenses are granted
- Issue time-limited or perpetual commercial licenses to restaurants, food brands, or individuals
- Record immutable attribution credits for collaborators and contributors
- Transfer recipe ownership to another principal

All payments are settled in STX (microSTX). A configurable platform fee is deducted from each license transaction and routed to a treasury address.

---

## Features

**Recipe Registration and Ownership**
Chefs register recipes by submitting metadata and a SHA-256 content hash of the full recipe document. Ownership is tied to the registering wallet. Recipes can be transferred to another principal at any time.

**Commercial Licensing**
Anyone can acquire a license to a recipe by paying the owner's required royalty fee. Licenses can be personal, commercial, or exclusive, and can be set to expire after a specified number of Stacks blocks or granted as perpetual. Owners may pause new license acquisitions at any time.

**Automated Royalty Splits**
When a license is acquired, the contract automatically splits the payment: a platform fee goes to the treasury and the remainder goes directly to the recipe owner. No manual withdrawal step is required.

**Immutable Attribution**
Owners and active licensees can record on-chain attribution credits for collaborators. Once written, these records cannot be overwritten, creating a permanent, verifiable credit trail.

**Revenue Tracking**
The contract tracks total earnings and license count per recipe for transparent reporting.

**Platform Governance**
The contract owner can update the platform treasury address and adjust the platform fee rate up to a maximum of 10%.

---

## Contract Architecture

### Constants

| Constant | Value | Description |
|---|---|---|
| `MAX-ROYALTY-BPS` | 5000 | Maximum royalty a recipe owner can set (50%) |
| `PLATFORM-FEE-BPS` | 250 | Default platform fee (2.5%) |
| `BPS-DENOMINATOR` | 10000 | Basis point divisor used in fee calculations |

### Data Structures

**recipes**
The core registry. Keyed by `recipe-id`.

| Field | Type | Description |
|---|---|---|
| `owner` | principal | Current recipe owner |
| `title` | string-ascii 128 | Recipe title |
| `description` | string-ascii 512 | Short description |
| `cuisine-tag` | string-ascii 64 | Cuisine category label |
| `content-hash` | buff 32 | SHA-256 hash of the full recipe document |
| `royalty-bps` | uint | Royalty rate in basis points |
| `is-paused` | bool | Whether new licenses are paused |
| `registered-at` | uint | Block height at registration |
| `updated-at` | uint | Block height of last update |

**chef-recipes**
Secondary index mapping each chef principal to a list of their recipe IDs (up to 500 per address).

**licenses**
All license grants. Keyed by `license-id`.

| Field | Type | Description |
|---|---|---|
| `recipe-id` | uint | Associated recipe |
| `licensee` | principal | Address holding the license |
| `license-type` | string-ascii 32 | "personal", "commercial", or "exclusive" |
| `fee-paid` | uint | Total uSTX paid at grant time |
| `granted-at` | uint | Block height when granted |
| `expires-at` | uint | Block height of expiry; 0 means perpetual |
| `is-active` | bool | Whether the license is currently active |
| `usage-note` | string-ascii 256 | Optional context provided by the licensee |

**recipe-licensee-index**
Quick lookup from `(recipe-id, licensee)` to `license-id`.

**attributions**
Immutable credit records. Keyed by `(recipe-id, attributed-to)`. Each entry records who granted the credit, a note, and the block height.

**recipe-revenue**
Tracks `total-earned` (in uSTX) and `license-count` per recipe.

---

## Contract Functions

### Read-Only Functions

These functions do not modify state and can be called at no cost.

---

#### `get-recipe`

```
(get-recipe (recipe-id uint))
```

Returns the full recipe record for the given ID, or `none` if not found.

---

#### `get-license`

```
(get-license (license-id uint))
```

Returns the full license record for the given license ID, or `none` if not found.

---

#### `get-license-by-recipe-licensee`

```
(get-license-by-recipe-licensee (recipe-id uint) (licensee principal))
```

Returns the license record for a specific `(recipe-id, licensee)` pair using the index map. Returns `none` if no license exists for that combination.

---

#### `get-chef-recipes`

```
(get-chef-recipes (chef principal))
```

Returns the list of recipe IDs registered by the given chef. Returns an empty list if the chef has no registered recipes.

---

#### `get-recipe-revenue`

```
(get-recipe-revenue (recipe-id uint))
```

Returns `{ total-earned: uint, license-count: uint }` for the given recipe. Returns zeroed values if no revenue data exists yet.

---

#### `get-attribution`

```
(get-attribution (recipe-id uint) (attributed-to principal))
```

Returns the attribution record for the given `(recipe-id, attributed-to)` pair, or `none` if none has been recorded.

---

#### `is-license-valid`

```
(is-license-valid (license-id uint))
```

Returns `true` if the license exists, is active, and has not expired based on the current block height. Returns `false` otherwise.

---

#### `get-next-recipe-id`

```
(get-next-recipe-id)
```

Returns the next recipe ID that will be assigned on the next `register-recipe` call.

---

#### `get-next-license-id`

```
(get-next-license-id)
```

Returns the next license ID that will be assigned on the next `acquire-license` call.

---

#### `get-platform-info`

```
(get-platform-info)
```

Returns a tuple containing:
- `treasury` - current platform treasury address
- `fee-bps` - current platform fee in basis points
- `recipe-count` - total recipes registered
- `license-count` - total licenses granted

---

### Recipe Management

---

#### `register-recipe`

```
(register-recipe
  (title        (string-ascii 128))
  (description  (string-ascii 512))
  (cuisine-tag  (string-ascii 64))
  (content-hash (buff 32))
  (royalty-bps  uint))
```

Registers a new recipe and assigns ownership to the transaction sender. The `content-hash` should be a SHA-256 hash of the full recipe document stored off-chain. The `royalty-bps` sets how much of any license fee goes to the owner (up to 5000, or 50%).

Returns `(ok recipe-id)` on success.

**Preconditions**
- `royalty-bps` must not exceed `MAX-ROYALTY-BPS` (5000)
- `title` must be a non-empty string

---

#### `update-recipe-metadata`

```
(update-recipe-metadata
  (recipe-id   uint)
  (description (string-ascii 512))
  (cuisine-tag (string-ascii 64))
  (royalty-bps uint))
```

Updates the description, cuisine tag, and royalty rate for an existing recipe. The title and content hash are not modified by this function. Only the current owner may call this.

Returns `(ok true)` on success.

**Preconditions**
- Recipe must exist
- Caller must be the recipe owner
- `royalty-bps` must not exceed `MAX-ROYALTY-BPS`

---

#### `update-recipe-content`

```
(update-recipe-content
  (recipe-id    uint)
  (content-hash (buff 32)))
```

Publishes a new content hash for a recipe, recording a revision on-chain. Use this when the recipe document is updated and a new SHA-256 hash is generated. Only the current owner may call this.

Returns `(ok true)` on success.

**Preconditions**
- Recipe must exist
- Caller must be the recipe owner

---

#### `set-recipe-paused`

```
(set-recipe-paused (recipe-id uint) (paused bool))
```

Toggles the licensing pause state for a recipe. When paused, no new licenses can be acquired. Existing licenses are not affected. Only the current owner may call this.

Returns `(ok true)` on success.

**Preconditions**
- Recipe must exist
- Caller must be the recipe owner

---

#### `transfer-recipe`

```
(transfer-recipe (recipe-id uint) (new-owner principal))
```

Transfers ownership of a recipe to a new principal. The recipe is added to the new owner's chef index. The old owner's index is not modified (the ID remains in their list but ownership no longer applies).

Returns `(ok true)` on success.

**Preconditions**
- Recipe must exist
- Caller must be the current recipe owner

---

### Licensing

---

#### `acquire-license`

```
(acquire-license
  (recipe-id       uint)
  (license-type    (string-ascii 32))
  (duration-blocks uint)
  (usage-note      (string-ascii 256))
  (fee-amount      uint))
```

Acquires a license for a recipe by paying the required fee in uSTX. The payment is split automatically: the platform fee goes to the treasury and the remainder goes to the recipe owner.

- `license-type`: A string such as `"personal"`, `"commercial"`, or `"exclusive"`. Any non-empty string is accepted by the contract; conventions are enforced by the application layer.
- `duration-blocks`: Number of Stacks blocks before the license expires. Pass `u0` for a perpetual (non-expiring) license.
- `usage-note`: Optional free-text context from the licensee (up to 256 characters).
- `fee-amount`: Total uSTX the caller is paying. Must be at least `(royalty-bps / 10000) * fee-amount`. Effectively, the minimum fee is set by the owner's royalty rate applied to whatever amount is sent. The simplest approach is to query the recipe's `royalty-bps` and send at least that proportion as a fee.

Returns `(ok license-id)` on success.

**Preconditions**
- Recipe must exist and not be paused
- Caller must not be the recipe owner (self-licensing is prohibited)
- Caller must not already hold a license for this recipe
- `license-type` must be a non-empty string
- `fee-amount` must satisfy the minimum derived from `royalty-bps`
- Caller must hold sufficient STX to cover the full `fee-amount`

---

#### `revoke-license`

```
(revoke-license (license-id uint))
```

Revokes an active license. Only the recipe owner may call this, typically in response to a terms violation. The license is marked inactive but the record is preserved on-chain.

Returns `(ok true)` on success.

**Preconditions**
- License must exist
- Associated recipe must exist
- Caller must be the recipe owner
- License must currently be active

---

#### `surrender-license`

```
(surrender-license (license-id uint))
```

Allows a licensee to voluntarily deactivate their own license. No refund is issued. The record is preserved on-chain.

Returns `(ok true)` on success.

**Preconditions**
- License must exist
- Caller must be the licensee
- License must currently be active

---

### Attribution

---

#### `record-attribution`

```
(record-attribution
  (recipe-id     uint)
  (attributed-to principal)
  (note          (string-ascii 256)))
```

Records a permanent on-chain attribution credit for a collaborator or contributor. Only the recipe owner or an active licensee may grant attribution. Once recorded, the entry cannot be overwritten.

Returns `(ok true)` on success.

**Preconditions**
- Recipe must exist
- Caller must be the owner or hold a license for the recipe (active or not — the index check does not validate active status)
- No prior attribution record may exist for the given `(recipe-id, attributed-to)` pair

---

### Platform Administration

These functions are restricted to the `CONTRACT-OWNER` set at deployment.

---

#### `set-platform-treasury`

```
(set-platform-treasury (new-treasury principal))
```

Updates the address that receives platform fees on all future license transactions. Has no effect on previously paid fees.

Returns `(ok true)` on success.

---

#### `set-platform-fee-bps`

```
(set-platform-fee-bps (new-fee-bps uint))
```

Updates the platform fee rate. The value must not exceed `u1000` (10%). The new rate applies to all future license transactions.

Returns `(ok true)` on success.

---

## Error Reference

| Code | Constant | Description |
|---|---|---|
| u100 | `ERR-NOT-AUTHORIZED` | Caller does not have permission for this action |
| u101 | `ERR-RECIPE-NOT-FOUND` | No recipe exists for the given ID |
| u102 | `ERR-RECIPE-EXISTS` | Recipe already exists (reserved, not currently emitted) |
| u103 | `ERR-LICENSE-NOT-FOUND` | No license exists for the given ID |
| u104 | `ERR-LICENSE-EXISTS` | Caller already holds a license for this recipe |
| u105 | `ERR-LICENSE-EXPIRED` | License has passed its expiry block (reserved) |
| u106 | `ERR-LICENSE-NOT-ACTIVE` | License is not in an active state |
| u107 | `ERR-INVALID-FEE` | Platform fee exceeds the allowed maximum |
| u108 | `ERR-INSUFFICIENT-PAYMENT` | Fee amount is below the minimum required |
| u109 | `ERR-INVALID-DURATION` | Invalid duration value (reserved) |
| u110 | `ERR-ALREADY-ATTRIBUTED` | An attribution already exists for this principal and recipe |
| u111 | `ERR-SELF-LICENSE` | A recipe owner cannot license their own recipe |
| u112 | `ERR-INVALID-ROYALTY` | Royalty basis points exceed the allowed maximum |
| u113 | `ERR-TRANSFER-FAILED` | STX transfer failed (reserved) |
| u114 | `ERR-RECIPE-PAUSED` | Recipe is paused and not accepting new licenses |
| u115 | `ERR-INVALID-STRING` | A required string field was empty |

---

## Fee Model

All fees are calculated in basis points (bps) where 10000 bps = 100%.

**Platform fee** (default 2.5%, max 10%)

```
platform_fee = fee_amount * platform_fee_bps / 10000
```

**Owner share**

```
owner_share = fee_amount - platform_fee
```

**Minimum acceptable fee**

The `fee-amount` a licensee submits must satisfy:

```
fee_amount >= fee_amount * royalty_bps / 10000
```

In practice, the recipe owner's `royalty-bps` defines the royalty percentage. The licensee decides the total amount they pay; the contract ensures it is not below the royalty floor computed from that same amount. A well-behaved client should compute the minimum fee as:

```
minimum_fee = desired_payment_base * royalty_bps / (10000 - royalty_bps)
```

and submit a `fee_amount` that covers both the platform cut and the owner royalty.

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- Node.js 18+ (for test scripts, optional)
- A Stacks wallet with testnet STX for deployment

### Clone and Initialize

```bash
git clone https://github.com/your-org/umami
cd umami
clarinet check
```

### Project Structure

```
umami/
  contracts/
    umami.clar          # Main contract
  tests/
    umami_test.ts       # Test suite
  Clarinet.toml         # Project configuration
  settings/
    Devnet.toml
    Testnet.toml
    Mainnet.toml
```

### Add the Contract to Clarinet.toml

If starting from the source file directly, add the following to your `Clarinet.toml`:

```toml
[contracts.umami]
path = "contracts/umami.clar"
clarity_version = 2
epoch = "2.5"
```

---

## Testing

Run the full test suite against a local devnet:

```bash
clarinet test
```

Run a specific test file:

```bash
clarinet test tests/umami_test.ts
```

Launch the interactive REPL to call functions manually:

```bash
clarinet console
```

Example REPL session:

```clarity
;; Register a recipe
(contract-call? .umami register-recipe
  "Miso Ramen Base"
  "A deeply savory tonkotsu-miso blend"
  "Japanese"
  0x0102030405060708091011121314151617181920212223242526272829303132
  u500)

;; Read it back
(contract-call? .umami get-recipe u0)

;; Check platform info
(contract-call? .umami get-platform-info)
```

---

## Deployment

### Testnet

1. Configure your deployer wallet in `settings/Testnet.toml`.

2. Acquire testnet STX from the [Stacks faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

3. Deploy the contract:

```bash
clarinet deployments apply --testnet
```

4. Confirm the deployment on the [Stacks Explorer](https://explorer.hiro.so/?chain=testnet) by searching for your deployer address.

### Mainnet

1. Ensure your deployer wallet holds sufficient STX to cover the deployment transaction fee.

2. Review all constants before deploying. The `CONTRACT-OWNER` is set to `tx-sender` at deployment time — this is the address that will have administrative control over the platform treasury and fee rate.

3. Deploy:

```bash
clarinet deployments apply --mainnet
```

4. After deployment, verify `get-platform-info` returns the expected treasury and fee configuration.

5. If the treasury should differ from the deployer address, call `set-platform-treasury` immediately after deployment.

### Post-Deployment Checklist

- [ ] Confirm `CONTRACT-OWNER` is the intended governance address
- [ ] Call `get-platform-info` to verify initial state
- [ ] If needed, call `set-platform-treasury` to route fees to a multisig or DAO-controlled address
- [ ] Optionally call `set-platform-fee-bps` if the default 2.5% should be adjusted
- [ ] Index the contract address in your application configuration

---

## Security Considerations

**Content hash integrity**: The contract stores a SHA-256 hash of the off-chain recipe document. It is the responsibility of the application layer to ensure the document is stored durably (e.g., on IPFS or a content-addressed store) and that the hash submitted on-chain matches exactly.

**Chef index cap**: Each chef address can hold up to 500 recipe IDs in the `chef-recipes` index. Registrations beyond this limit will panic. Applications should surface this limit to users.

**No refunds on license revocation**: When an owner revokes a license, no STX is returned to the licensee. Refund logic, if needed, must be handled off-chain or through a separate escrow mechanism.

**Self-license prevention**: The contract explicitly rejects attempts by a recipe owner to acquire a license on their own recipe.

**Attribution permanence**: Attribution records are write-once. There is no update or delete path. Verify the `attributed-to` address before submitting.

**Platform fee cap**: The platform fee rate is capped at 10% (u1000 bps) by the contract. The royalty rate is capped at 50% (u5000 bps). These limits are enforced on-chain and cannot be bypassed by the contract owner.

**Ownership transfer is irreversible without cooperation**: There is no reclaim mechanism after `transfer-recipe`. Verify the recipient address before calling.

---

## License

This contract is released under the MIT License. See `LICENSE` for details.