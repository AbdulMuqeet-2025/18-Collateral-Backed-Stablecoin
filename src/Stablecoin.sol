// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title Stablecoin (18 decimals, intended $1 peg)
/// @notice Mint/burn are restricted to the owner, which must be the
///         StablecoinEngine. Ownership is transferred to the engine right
///         after deployment, so no EOA can mint unbacked tokens.
contract Stablecoin is ERC20, Ownable {
    error ZeroAmount();
    error ZeroAddress();

    constructor() ERC20("CollateralBackedStablecoin", "CBS") Ownable(msg.sender) {}

    function mint(address to, uint256 amount) external onlyOwner returns (bool) {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _mint(to, amount);
        return true;
    }

    /// @notice Burns tokens held by `from`. The engine only calls this with
    ///         its own balance, after pulling tokens via transferFrom, so a
    ///         user's tokens are never burned without their approval.
    function burn(address from, uint256 amount) external onlyOwner {
        if (amount == 0) revert ZeroAmount();
        _burn(from, amount);
    }
}
