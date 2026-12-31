# Assignment 18 — Collateral-Backed Stablecoin

This assignment is a full DeFi system, not just a token. The expected architecture is:
- Stablecoin token: mint/burn restricted to the engine.
- Engine: accepts approved collateral, tracks each user's deposited collateral and minted debt, calculates health factor, supports mint/redeem, and liquidates unsafe positions.
- Price feed: Chainlink AggregatorV3Interface adapter that normalizes feed decimals.
- Tests: collateral deposit, minting, price movement, health-factor decline, liquidation threshold, and liquidation payout.

## Dependency
```bash
forge install OpenZeppelin/openzeppelin-contracts
```
Use OpenZeppelin ERC20, Ownable/AccessControl, ReentrancyGuard, and SafeERC20. For local tests, deploy a mock ERC20 and mock Chainlink price feed. For testnet, configure the correct feed address and decimals for the selected network.

## Required calculations
Convert collateral value into USD using the feed's answer and decimals. Define a minimum collateral ratio and a health-factor formula. Reject stale/invalid price answers. A position becomes liquidatable when its health factor falls below the chosen threshold.

## Acceptance checklist
- User deposits collateral and mints stablecoin against it.
- Price-feed updates affect collateral value and health factor.
- A price drop can make a position liquidatable.
- A liquidator repays debt and receives the configured collateral plus a bounded bonus.
- Tests cover under-collateralized positions, insufficient collateral, stale/negative price data, and failed transfers.

Do not use real assets. This educational assignment requires explicit collateral parameters and a mock price feed for deterministic tests.

## Implementation (done) — chosen parameters

- **Minimum collateral ratio: 150%** — debt may not exceed collateral USD value / 1.5.
- **Health factor** = `collateralUSD * 10000 * 1e18 / (debt * 15000)`; `1e18` is exactly at the minimum ratio, below `1e18` is liquidatable, no debt = `type(uint256).max`.
- **Liquidation bonus: 10%** extra collateral to the liquidator, capped at the user's remaining collateral. Partial liquidation is allowed.
- **Stale price limit: 1 hour (3600 seconds)** — older, future-dated, non-positive, or incomplete-round answers revert.
- **Decimals:** feed answer and collateral amount are both normalized to 18 decimals using each contract's own `decimals()` (tested with an 8-decimal feed, 18- and 6-decimal collateral).
- **Scope:** one approved collateral token, fixed at deployment. Stablecoin is 18 decimals with a $1 peg; mint/burn only by the engine (token ownership transferred to the engine at deploy). Burn/liquidation pull stablecoins via `transferFrom`, so approval is required.

Files: `src/Stablecoin.sol`, `src/StablecoinEngine.sol` (deposit/mint/burn/redeem/liquidate, health factor, `ReentrancyGuard`, CEI, `SafeERC20`, custom errors, events), `src/interfaces/AggregatorV3Interface.sol` (local Chainlink interface), `test/mocks/` (mock ERC20 + mock feed), `test/StablecoinEngine.t.sol` (deposit+mint, over-mint revert, price drop + liquidation payout with bonus, healthy-liquidation revert, stale/negative price, burn/redeem, zero amounts, missing approval, engine-only mint). Deploy: `script/DeployStablecoin.s.sol` with `COLLATERAL_TOKEN` + `PRICE_FEED` in `.env` (see `.env.example`); run `forge test` locally, deploy manually on testnet only.
