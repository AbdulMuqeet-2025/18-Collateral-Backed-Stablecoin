// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Stablecoin} from "./Stablecoin.sol";
import {AggregatorV3Interface} from "./interfaces/AggregatorV3Interface.sol";

/// @title StablecoinEngine
/// @notice Over-collateralized stablecoin engine for ONE approved collateral
///         token (fixed at deployment). Parameters (see README):
///         - Minimum collateral ratio: 150% (debt <= collateralUSD / 1.5)
///         - Health factor = collateralUSD * 10000 * 1e18 / (debt * 15000);
///           liquidatable when health factor < 1e18
///         - Liquidation bonus: 10% extra collateral to the liquidator,
///           capped at the user's remaining collateral
///         - Price staleness: answers older than 1 hour (3600s) are rejected
///         - Feed decimals and collateral decimals are normalized to 18
contract StablecoinEngine is ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAmount();
    error ZeroAddress();
    error InsufficientCollateral(uint256 requested, uint256 available);
    error InsufficientDebt(uint256 requested, uint256 debt);
    error HealthFactorTooLow(uint256 healthFactor);
    error HealthFactorOk(uint256 healthFactor);
    error InvalidPrice(int256 answer);
    error StalePrice(uint256 updatedAt, uint256 currentTime);
    error IncompleteRound(uint80 roundId, uint80 answeredInRound);

    event CollateralDeposited(address indexed user, uint256 amount);
    event CollateralRedeemed(address indexed user, uint256 amount);
    event StablecoinMinted(address indexed user, uint256 amount);
    event StablecoinBurned(address indexed user, uint256 amount);
    event Liquidated(
        address indexed user,
        address indexed liquidator,
        uint256 debtCovered,
        uint256 collateralSeized
    );

    uint256 public constant PRECISION = 1e18;
    uint256 public constant MIN_COLLATERAL_RATIO_BPS = 15_000; // 150%
    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant LIQUIDATION_BONUS_BPS = 1_000; // 10%
    uint256 public constant MAX_PRICE_AGE = 3600; // 1 hour, in seconds
    uint256 public constant MIN_HEALTH_FACTOR = 1e18;

    IERC20 public immutable collateralToken;
    AggregatorV3Interface public immutable priceFeed;
    Stablecoin public immutable stablecoin;
    uint8 public immutable collateralDecimals;
    uint8 public immutable feedDecimals;

    mapping(address user => uint256 amount) private s_collateralBalances;
    mapping(address user => uint256 amount) private s_debt;

    constructor(address collateralToken_, address priceFeed_, address stablecoin_) {
        if (collateralToken_ == address(0) || priceFeed_ == address(0) || stablecoin_ == address(0)) {
            revert ZeroAddress();
        }
        collateralToken = IERC20(collateralToken_);
        priceFeed = AggregatorV3Interface(priceFeed_);
        stablecoin = Stablecoin(stablecoin_);
        collateralDecimals = IERC20Metadata(collateralToken_).decimals();
        feedDecimals = AggregatorV3Interface(priceFeed_).decimals();
    }

    // ------------------------------------------------------------------
    // User actions
    // ------------------------------------------------------------------

    function depositCollateral(uint256 amount) public nonReentrant {
        if (amount == 0) revert ZeroAmount();
        // Effects before interaction (CEI); a failed transfer reverts all.
        s_collateralBalances[msg.sender] += amount;
        emit CollateralDeposited(msg.sender, amount);
        collateralToken.safeTransferFrom(msg.sender, address(this), amount);
    }

    function mintStablecoin(uint256 amount) public nonReentrant {
        if (amount == 0) revert ZeroAmount();
        s_debt[msg.sender] += amount;
        _revertIfHealthFactorTooLow(msg.sender);
        emit StablecoinMinted(msg.sender, amount);
        stablecoin.mint(msg.sender, amount);
    }

    function depositCollateralAndMint(uint256 collateralAmount, uint256 mintAmount) external {
        depositCollateral(collateralAmount);
        mintStablecoin(mintAmount);
    }

    function burnStablecoin(uint256 amount) public nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 debt = s_debt[msg.sender];
        if (amount > debt) revert InsufficientDebt(amount, debt);
        s_debt[msg.sender] = debt - amount;
        emit StablecoinBurned(msg.sender, amount);
        // Pull the tokens first (needs user approval), then burn engine balance.
        IERC20(address(stablecoin)).safeTransferFrom(msg.sender, address(this), amount);
        stablecoin.burn(address(this), amount);
    }

    function redeemCollateral(uint256 amount) public nonReentrant {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = s_collateralBalances[msg.sender];
        if (amount > balance) revert InsufficientCollateral(amount, balance);
        s_collateralBalances[msg.sender] = balance - amount;
        _revertIfHealthFactorTooLow(msg.sender);
        emit CollateralRedeemed(msg.sender, amount);
        collateralToken.safeTransfer(msg.sender, amount);
    }

    function burnAndRedeem(uint256 burnAmount, uint256 redeemAmount) external {
        burnStablecoin(burnAmount);
        redeemCollateral(redeemAmount);
    }

    /// @notice Repay part/all of an unsafe user's debt and receive that value
    ///         in collateral plus a 10% bonus (capped at their collateral).
    /// @dev Partial liquidation is allowed and the position may remain below
    ///      a health factor of 1 if the price crashed hard; it can then be
    ///      liquidated again. The liquidator must hold and approve the
    ///      stablecoin amount being repaid.
    function liquidate(address user, uint256 debtToCover) external nonReentrant {
        if (debtToCover == 0) revert ZeroAmount();
        uint256 healthFactor = getHealthFactor(user);
        if (healthFactor >= MIN_HEALTH_FACTOR) revert HealthFactorOk(healthFactor);
        uint256 debt = s_debt[user];
        if (debtToCover > debt) revert InsufficientDebt(debtToCover, debt);

        uint256 collateralForDebt = getTokenAmountFromUsd(debtToCover);
        uint256 bonus = (collateralForDebt * LIQUIDATION_BONUS_BPS) / BPS_DENOMINATOR;
        uint256 collateralToSeize = collateralForDebt + bonus;
        uint256 userCollateral = s_collateralBalances[user];
        if (collateralToSeize > userCollateral) collateralToSeize = userCollateral;

        // Effects first.
        s_debt[user] = debt - debtToCover;
        s_collateralBalances[user] = userCollateral - collateralToSeize;
        emit Liquidated(user, msg.sender, debtToCover, collateralToSeize);

        IERC20(address(stablecoin)).safeTransferFrom(msg.sender, address(this), debtToCover);
        stablecoin.burn(address(this), debtToCover);
        collateralToken.safeTransfer(msg.sender, collateralToSeize);
    }

    // ------------------------------------------------------------------
    // Views / pricing
    // ------------------------------------------------------------------

    /// @notice Latest collateral price in USD, normalized to 18 decimals.
    /// @dev Rejects non-positive answers, incomplete rounds and stale data.
    function getPriceUsd18() public view returns (uint256) {
        (uint80 roundId, int256 answer,, uint256 updatedAt, uint80 answeredInRound) =
            priceFeed.latestRoundData();
        if (answer <= 0) revert InvalidPrice(answer);
        if (answeredInRound < roundId) revert IncompleteRound(roundId, answeredInRound);
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_PRICE_AGE) {
            revert StalePrice(updatedAt, block.timestamp);
        }
        uint256 price = uint256(answer);
        if (feedDecimals < 18) {
            price *= 10 ** (18 - feedDecimals);
        } else if (feedDecimals > 18) {
            price /= 10 ** (feedDecimals - 18);
        }
        return price;
    }

    /// @notice USD value (18 decimals) of a collateral amount (token units).
    function getUsdValue(uint256 collateralAmount) public view returns (uint256) {
        return (collateralAmount * getPriceUsd18()) / (10 ** collateralDecimals);
    }

    /// @notice Collateral amount (token units) worth `usdAmount` (18 decimals).
    function getTokenAmountFromUsd(uint256 usdAmount) public view returns (uint256) {
        return (usdAmount * (10 ** collateralDecimals)) / getPriceUsd18();
    }

    function getCollateralBalance(address user) external view returns (uint256) {
        return s_collateralBalances[user];
    }

    function getDebt(address user) external view returns (uint256) {
        return s_debt[user];
    }

    function getCollateralValueUsd(address user) public view returns (uint256) {
        return getUsdValue(s_collateralBalances[user]);
    }

    function getAccountInfo(address user)
        external
        view
        returns (uint256 collateralAmount, uint256 debt, uint256 collateralValueUsd, uint256 healthFactor)
    {
        collateralAmount = s_collateralBalances[user];
        debt = s_debt[user];
        collateralValueUsd = getUsdValue(collateralAmount);
        healthFactor = _healthFactor(collateralValueUsd, debt);
    }

    /// @notice 1e18 = exactly at the 150% minimum ratio. No debt = max.
    function getHealthFactor(address user) public view returns (uint256) {
        return _healthFactor(getCollateralValueUsd(user), s_debt[user]);
    }

    function _healthFactor(uint256 collateralValueUsd, uint256 debt) internal pure returns (uint256) {
        if (debt == 0) return type(uint256).max;
        return (collateralValueUsd * BPS_DENOMINATOR * PRECISION) / (debt * MIN_COLLATERAL_RATIO_BPS);
    }

    function _revertIfHealthFactorTooLow(address user) internal view {
        uint256 healthFactor = getHealthFactor(user);
        if (healthFactor < MIN_HEALTH_FACTOR) revert HealthFactorTooLow(healthFactor);
    }
}
