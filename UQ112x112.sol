// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/**
 *
 * @title UQ112x112 Library
 * @author lumos-codes-dev
 * @notice Library for handling binary fixed point numbers
 */
library UQ112x112 {
    //solhint-disable-next-line state-visibility
    uint224 constant Q112 = 2 ** 112;

    /**
     * @notice Encode a uint112 as a UQ112x112
     * @param y The uint112 number to encode
     * @return z The encoded UQ112x112 number
     */
    function encode(uint112 y) internal pure returns (uint224 z) {
        z = uint224(y) * Q112;
    }

    /**
     * @notice Divide a UQ112x112 number by a uint112 number
     * @param x The UQ112x112 number to be divided
     * @param y The uint112 number to divide by
     * @return z The result of the division as a UQ112x112 number
     */
    function uqdiv(uint224 x, uint112 y) internal pure returns (uint224 z) {
        z = x / uint224(y);
    }
}
