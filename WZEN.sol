// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/**
 * @title WZEN - Wrapped Zen Token
 * @author lumos-codes-dev
 * @notice A simple wrapped token contract for Zen native coin
 */
contract WZEN is ERC20("Wrapped ZEN", "WZEN") {
    /**
     * @notice Emitted when deposit occurs
     * @param to Address of the deposit owner
     * @param amount Amount deposited
     */
    event Deposit(address indexed to, uint256 amount);

    /**
     * @notice Emitted when withdrawal occurs
     * @param from Address of the deposit owner
     * @param amount Amount withdrawn
     */
    event Withdrawal(address indexed from, uint256 amount);

    /**
     * @notice Thrown when the transfer of native coins fails
     */
    error WZEN__TransferFailed();

    /**
     * @notice Receive function to accept native coins
     */
    receive() external payable {
        _deposit(_msgSender(), msg.value);
    }

    /**
     * @notice Deposit native coins and receive WZEN tokens
     * @dev Emits a {Deposit} event
     */
    function deposit() external payable {
        _deposit(_msgSender(), msg.value);
    }

    /**
     * @notice Withdraw native coins by burning WZEN tokens
     * @dev Emits a {Withdrawal} event
     * @param amount The amount of WZEN tokens to burn for withdrawal
     */
    function withdraw(uint256 amount) external {
        _burn(_msgSender(), amount);
        emit Withdrawal(_msgSender(), amount);

        _safeTransferETH(_msgSender(), amount);
    }

    /**
     * @notice Internal function to handle deposits
     * @param to The address to credit the deposit to
     * @param amount The amount to deposit
     */
    function _deposit(address to, uint256 amount) internal {
        _mint(to, amount);
        emit Deposit(to, amount);
    }

    /**
     * @notice Internal function to safely transfer native coins
     * @param to The recipient address
     * @param value The amount to transfer
     */
    function _safeTransferETH(address to, uint256 value) internal {
        (bool success, ) = to.call{value: value}("");
        require(success, WZEN__TransferFailed());
    }
}
