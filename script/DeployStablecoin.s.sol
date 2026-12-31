// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Stablecoin} from "../src/Stablecoin.sol";
import {StablecoinEngine} from "../src/StablecoinEngine.sol";

/// @notice Deploys the stablecoin + engine and hands mint/burn rights to the
///         engine. Requires COLLATERAL_TOKEN and PRICE_FEED (the Chainlink
///         AggregatorV3 feed for that collateral on the target network) in
///         .env. Run manually; do not use real assets.
contract DeployStablecoin is Script {
    function run() external returns (address stablecoinAddress, address engineAddress) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address collateralToken = vm.envAddress("COLLATERAL_TOKEN");
        address priceFeed = vm.envAddress("PRICE_FEED");

        vm.startBroadcast(deployerKey);
        Stablecoin stablecoin = new Stablecoin();
        StablecoinEngine engine = new StablecoinEngine(collateralToken, priceFeed, address(stablecoin));
        stablecoin.transferOwnership(address(engine));
        vm.stopBroadcast();

        stablecoinAddress = address(stablecoin);
        engineAddress = address(engine);
        console.log("Stablecoin:", stablecoinAddress);
        console.log("StablecoinEngine:", engineAddress);
        console.log("Collateral token:", collateralToken);
        console.log("Price feed:", priceFeed);
    }
}
