// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AggregatorV3Interface} from "../../src/interfaces/AggregatorV3Interface.sol";

/// @notice Test-only Chainlink-style feed. `updateAnswer` refreshes the
///         timestamp; `setUpdatedAt` lets tests simulate stale data.
contract MockPriceFeed is AggregatorV3Interface {
    uint8 private immutable i_decimals;
    int256 private s_answer;
    uint256 private s_updatedAt;
    uint80 private s_roundId;

    constructor(uint8 decimals_, int256 initialAnswer) {
        i_decimals = decimals_;
        s_answer = initialAnswer;
        s_updatedAt = block.timestamp;
        s_roundId = 1;
    }

    function updateAnswer(int256 newAnswer) external {
        s_answer = newAnswer;
        s_updatedAt = block.timestamp;
        s_roundId += 1;
    }

    function setUpdatedAt(uint256 updatedAt) external {
        s_updatedAt = updatedAt;
    }

    function decimals() external view returns (uint8) {
        return i_decimals;
    }

    function description() external pure returns (string memory) {
        return "MockPriceFeed";
    }

    function version() external pure returns (uint256) {
        return 1;
    }

    function getRoundData(uint80)
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (s_roundId, s_answer, s_updatedAt, s_updatedAt, s_roundId);
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (s_roundId, s_answer, s_updatedAt, s_updatedAt, s_roundId);
    }
}
