// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/**
 * @title Math Library
 * @author lumos-codes-dev
 * @notice Library for basic math operations
 */
library Math {
    /**
     * @notice Returns the smaller of two numbers
     * @param x First number
     * @param y Second number
     * @return z Smaller number
     */
    function min(uint256 x, uint256 y) internal pure returns (uint256 z) {
        z = x < y ? x : y;
    }

    /**
     * @notice Returns the square root of a number
     * @dev Uses the Babylonian method to compute the square root
     * @param y Number to compute the square root of
     * @return z Square root of the number
     */
    function sqrt(uint256 y) internal pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint256 x = y / 2 + 1;
            while (x < z) {
                z = x;
                x = (y / x + x) / 2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }
}
