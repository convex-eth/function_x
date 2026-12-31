# Convex-Function(x) Staking Platform

## Development

Run from the repository root with Foundry installed:

```sh
git submodule update --init --recursive
forge build
forge test
```

- `src/` contains the contracts and interfaces. The compiler settings match the previous Truffle build (Solidity 0.8.10, London, optimizer enabled with 200 runs).
- `lib/` pins OpenZeppelin Contracts v4.9.6 and forge-std v1.12.0 as Git submodules.
- `test/` contains Forge tests. `tests_old/` archives the original Truffle tests and deployment scripts; Foundry does not run them. Node and Truffle are not required.
- `contracts.json` records the existing deployment addresses. Building this repository does not change them.

By default the fork tests are skipped. To include them, set `MAINNET_RPC_URL` to an Ethereum archive endpoint and run `forge test`. Block `19,732,410` covers owner-only rebalance registration and a WBTC deposit and exit on the replacement Booster. The staking tests use blocks `20,800,000` (CRV/wstETH) and `25,880,000` (minted and gauge FXN). Block `26,697,000` covers historical fee sweeping and voting. Block `26,740,309` covers expired gauge FXN, registry fees, the replacement handoff and gauge registration through both Boosters, including a vault stake/exit on the deployed stack. Nothing is broadcast by the tests.

## Booster fees and voting

- `setPoolFees(uint256)` is owner-only on an active Booster. Supply one total fee in basis points; the voter proxy calls `FeeRegistry.setFees(uint256)`. The registry enforces the cap.
- `claimFees()` is permissionless. It claims as the voter proxy, sweeps the proxy's **entire configured fee-token balance** into the fee queue and calls `processFees()`. This includes fees claimed earlier by a third party.
- Only the owner can call `setVotingDelegate(address)`. The owner and the current voting delegate can call `voteGaugeWeight` and `setDelegate`. The latter updates an external delegation registry, not Booster permissions.
- Setting the voting delegate to `address(0)` restores owner-only voting. This does not undo existing gauge votes or external registry delegations. The delegate does not receive administrative privileges.

## Overview

The Convex-Function(x) staking platform allows users to trustlessly stake positions on the Function(x) Gauge system while borrowing Convex's boosting power via veFXN. The Convex system creates unique proxy vaults for each user which only they can control.  This isolates deposits and keeps the user in control of their funds without any risk of admin controls gaining access.  These proxies are then given permission to share in using Convex's veFXN which increases farming efficiency.  In return for this boost, Convex takes a percentage of FXN farmed as a fee.

## Pool Creation Flow

#### Convex Creates Vault Implementation Contracts
This implmentation contract is a proxy staking interface to the underlying gauge. Allowing various implementations allows Convex to adapt to different products and staking contracts. For example, erc20 staking and uniswap v3 nft staking.
(Reference: StakingProxyERC20.sol)

#### Add a pool
- **Liquidity only:** [PoolManager](src/boosting/PoolManager.sol) accepts `addPool(gaugeIndex)` for FX controller type `0`. It reads the staking token from the gauge, uses the governance-approved ERC20 implementation and rejects inactive FX gauges or gauges with a live Convex pool. After deactivation, the same active gauge can get a new PID without changing existing vaults.
- **Rebalance:** Only the replacement Booster's owner can call `Booster.addPool(implementation, pool, pool.asset())` for a rebalance implementation. Supply the actual staking pool, not the voting gauge. No PoolManager change is needed.

Set **Booster.poolManager**, not **PoolRegistry.operator**. Booster must remain the registry operator to create user vaults. The replacement script whitelists two listing operators at deployment, with `useOpererators() == true` and `implementation() == address(0)` until governance approves the ERC20 template.

#### Pools Can Be Marked Inactive To Stop Vault Creation
The replacement Booster's owner or configured pool manager can call `Booster.deactivatePool(pid)` to stop new vault creation without changing existing vaults. The owner can call it directly. PoolManager's listing operators do not gain this permission.
(Reference: PoolRegistry.sol, Booster.sol)

## General User Flow

#### User Creates A Personal Vault
A user first clones a pool's implementation contract and assigns themselves as the owner. Only the owner can interact with this proxy vault.
(Reference: Booster.sol, PoolRegistry.sol)

#### Convex Enables User Vault To Use Its veFXN Boosting Power
At time of creation, Convex tells the underlying gauge contract that the user vault can share in Convex's boosting power via veFXN.
(Reference: Booster.sol, StakingProxyBase.sol)

#### User Interacts with Vault As A Proxy To Stake On Function(x)'s Gauge System
Users interact with the proxy vault in the same way they would interact with the underlying gauge contract.
(Reference: StakingProxyERC20.sol)

#### When User Rewards Are Claimed, A Fee Is Applied To FXN Tokens
Use `eth_call` to preview `earned()` and `getReward()` to claim. ERC20 V2 checkpoints the gauge without minting or transferring rewards. It quotes pending and already-held FXN together, net of fees. Gauge extras, including additional FXN, are quoted separately and paid directly to the owner on claim.

Rebalance V3 vaults still collect gauge rewards if `earned()` is sent as a transaction. They forward eligible non-FXN extras to the owner and leave FXN for fee processing by `getReward()`. Both vault types only quote Convex rewards during `earned()`.
(Reference: StakingProxyERC20.sol, StakingProxyRebalancePool.sol, StakingProxyBase.sol)


## Design Decisions

- User funds are controlled soley by user owned "vaults". Admin never has access to funds.
- Vault functions that admin does keep control of relates to boost (set what vefxn proxy a vault uses) and fees.
- There are hard coded upper limits to fees.
- Creating a vault requires an extra transaction to begin. Why vaults? Funds are never co-mingled with other users. Rewards are directly linked to the vault so no trailing reward structure or harvesting is required.  Allow users to execute arbitrary functions within limits (example: claim an airdrop).  
