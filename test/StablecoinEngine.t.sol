// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Stablecoin} from "../src/Stablecoin.sol";
import {StablecoinEngine} from "../src/StablecoinEngine.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockPriceFeed} from "./mocks/MockPriceFeed.sol";

contract StablecoinEngineTest is Test {
    uint8 internal constant FEED_DECIMALS = 8;
    int256 internal constant INITIAL_PRICE = 2000e8; // $2,000 with 8 decimals

    MockERC20 internal collateral;
    MockPriceFeed internal feed;
    Stablecoin internal stablecoin;
    StablecoinEngine internal engine;

    address internal user = makeAddr("user");
    address internal liquidator = makeAddr("liquidator");

    function setUp() public {
        collateral = new MockERC20("Wrapped Ether", "WETH", 18);
        feed = new MockPriceFeed(FEED_DECIMALS, INITIAL_PRICE);
        stablecoin = new Stablecoin();
        engine = new StablecoinEngine(address(collateral), address(feed), address(stablecoin));
        stablecoin.transferOwnership(address(engine));

        collateral.mint(user, 100 ether);
        collateral.mint(liquidator, 100 ether);
        vm.prank(user);
        collateral.approve(address(engine), type(uint256).max);
        vm.prank(liquidator);
        collateral.approve(address(engine), type(uint256).max);
    }

    function _openPosition(address who, uint256 collateralAmount, uint256 mintAmount) internal {
        vm.startPrank(who);
        engine.depositCollateral(collateralAmount);
        engine.mintStablecoin(mintAmount);
        vm.stopPrank();
    }

    function test_PriceDecimalsNormalizedTo18() public view {
        assertEq(engine.getPriceUsd18(), 2000e18);
        assertEq(engine.getUsdValue(1 ether), 2000e18);
        assertEq(engine.getTokenAmountFromUsd(2000e18), 1 ether);
    }

    function test_DepositAndMint() public {
        _openPosition(user, 10 ether, 5000e18);
        assertEq(engine.getCollateralBalance(user), 10 ether);
        assertEq(engine.getDebt(user), 5000e18);
        assertEq(stablecoin.balanceOf(user), 5000e18);
        assertEq(engine.getCollateralValueUsd(user), 20_000e18);
        // HF = 20000 * 10000 / (5000 * 15000) = 2.666...
        assertEq(engine.getHealthFactor(user), 2_666_666_666_666_666_666);
    }

    function test_OverMintReverts() public {
        vm.startPrank(user);
        engine.depositCollateral(10 ether); // $20,000 -> max debt $13,333.33
        vm.expectRevert(
            abi.encodeWithSelector(StablecoinEngine.HealthFactorTooLow.selector, 666_666_666_666_666_666)
        );
        engine.mintStablecoin(20_000e18);
        vm.stopPrank();
        assertEq(engine.getDebt(user), 0, "failed mint must not create debt");
    }

    function test_ZeroAmountsRevert() public {
        vm.startPrank(user);
        vm.expectRevert(StablecoinEngine.ZeroAmount.selector);
        engine.depositCollateral(0);
        vm.expectRevert(StablecoinEngine.ZeroAmount.selector);
        engine.mintStablecoin(0);
        vm.expectRevert(StablecoinEngine.ZeroAmount.selector);
        engine.burnStablecoin(0);
        vm.expectRevert(StablecoinEngine.ZeroAmount.selector);
        engine.redeemCollateral(0);
        vm.stopPrank();
    }

    function test_DepositWithoutApprovalReverts() public {
        address noApproval = makeAddr("noApproval");
        collateral.mint(noApproval, 1 ether);
        vm.prank(noApproval);
        vm.expectRevert(); // SafeERC20 wraps the failed transferFrom
        engine.depositCollateral(1 ether);
        assertEq(engine.getCollateralBalance(noApproval), 0);
    }

    function test_OnlyEngineCanMintStablecoin() public {
        vm.prank(user);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, user));
        stablecoin.mint(user, 1e18);
    }

    function test_BurnAndRedeem() public {
        _openPosition(user, 10 ether, 5000e18);
        vm.startPrank(user);
        stablecoin.approve(address(engine), 2000e18);
        engine.burnStablecoin(2000e18);
        assertEq(engine.getDebt(user), 3000e18);
        assertEq(stablecoin.balanceOf(user), 3000e18);
        engine.redeemCollateral(4 ether); // $12,000 left vs $3,000 debt: still safe
        vm.stopPrank();
        assertEq(engine.getCollateralBalance(user), 6 ether);
        assertEq(collateral.balanceOf(user), 94 ether);
    }

    function test_RedeemThatBreaksHealthFactorReverts() public {
        _openPosition(user, 10 ether, 5000e18);
        vm.prank(user);
        vm.expectRevert(); // leaving 3 ETH ($6,000) vs $5,000 debt -> HF 0.8
        engine.redeemCollateral(7 ether);
        assertEq(engine.getCollateralBalance(user), 10 ether);
    }

    function test_PriceDropMakesPositionLiquidatableAndPaysBonus() public {
        _openPosition(user, 10 ether, 5000e18);
        _openPosition(liquidator, 100 ether, 10_000e18); // liquidator needs stablecoins to repay with

        feed.updateAnswer(600e8); // $2,000 -> $600: user collateral now $6,000 vs $5,000 debt
        assertEq(engine.getHealthFactor(user), 800_000_000_000_000_000); // 0.8e18

        uint256 liquidatorCollateralBefore = collateral.balanceOf(liquidator);
        vm.startPrank(liquidator);
        stablecoin.approve(address(engine), 1000e18);
        engine.liquidate(user, 1000e18);
        vm.stopPrank();

        // $1,000 at $600 = 1.666... ETH, +10% bonus = 1.833... ETH seized.
        assertEq(collateral.balanceOf(liquidator) - liquidatorCollateralBefore, 1_833_333_333_333_333_332);
        assertEq(engine.getDebt(user), 4000e18);
        assertEq(engine.getCollateralBalance(user), 10 ether - 1_833_333_333_333_333_332);
        assertEq(stablecoin.balanceOf(liquidator), 9000e18);
    }

    function test_CannotLiquidateHealthyPosition() public {
        _openPosition(user, 10 ether, 5000e18);
        vm.prank(liquidator);
        vm.expectRevert(
            abi.encodeWithSelector(StablecoinEngine.HealthFactorOk.selector, 2_666_666_666_666_666_666)
        );
        engine.liquidate(user, 1000e18);
    }

    function test_StalePriceReverts() public {
        _openPosition(user, 10 ether, 5000e18);
        vm.warp(block.timestamp + 3601); // older than MAX_PRICE_AGE (1 hour)
        vm.expectRevert();
        engine.getHealthFactor(user);
        vm.prank(user);
        vm.expectRevert();
        engine.mintStablecoin(1e18);
    }

    function test_NegativePriceReverts() public {
        _openPosition(user, 10 ether, 5000e18);
        feed.updateAnswer(-1);
        vm.expectRevert(abi.encodeWithSelector(StablecoinEngine.InvalidPrice.selector, int256(-1)));
        engine.getHealthFactor(user);
    }

    function test_SixDecimalCollateral() public {
        MockERC20 collateral6 = new MockERC20("USD Coin", "USDC", 6);
        Stablecoin stable2 = new Stablecoin();
        StablecoinEngine engine2 =
            new StablecoinEngine(address(collateral6), address(feed), address(stable2));
        stable2.transferOwnership(address(engine2));

        collateral6.mint(user, 10_000_000); // 10 tokens (6 decimals) at $2,000 = $20,000
        vm.startPrank(user);
        collateral6.approve(address(engine2), type(uint256).max);
        engine2.depositCollateral(10_000_000);
        engine2.mintStablecoin(5000e18);
        vm.stopPrank();
        assertEq(engine2.getCollateralValueUsd(user), 20_000e18);
        assertEq(engine2.getHealthFactor(user), 2_666_666_666_666_666_666);
    }
}
