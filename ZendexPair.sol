// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IZendexPair} from "./interfaces/IZendexPair.sol";
import {ZendexERC20} from "./ZendexERC20.sol";
import {Math} from "./libraries/Math.sol";
import {UQ112x112} from "./libraries/UQ112x112.sol";
import {IZendexFactory} from "./interfaces/IZendexFactory.sol";
import {IZendexCallee} from "./interfaces/IZendexCallee.sol";

/**
 * @title ZendexPair
 * @author lumos-codes-dev
 * @notice Implementation of the Zendex Pair contract
 */
contract ZendexPair is IZendexPair, ZendexERC20, ReentrancyGuard {
    using UQ112x112 for uint224;
    using SafeERC20 for IERC20;

    /// @notice Minimum liquidity constant
    uint256 public constant MINIMUM_LIQUIDITY = 10 ** 3;

    /// @notice Address of the factory contract
    address public factory;

    /// @notice Address of token0
    address public token0;

    /// @notice Address of token1
    address public token1;

    /// @notice Reserve of token0
    /// @dev Uses single storage slot, accessible via getReserves
    uint112 private reserve0;

    /// @notice Reserve of token1
    /// @dev Uses single storage slot, accessible via getReserves
    uint112 private reserve1;

    /// @notice Last block timestamp
    /// @dev Uses single storage slot, accessible via getReserves
    uint32 private blockTimestampLast;

    /// @notice Cumulative price of token0
    uint256 public price0CumulativeLast;

    /// @notice Cumulative price of token1
    uint256 public price1CumulativeLast;

    /// @notice Last value of k
    /// @dev reserve0 * reserve1, as of immediately after the most recent liquidity event
    uint256 public kLast;

    /**
     * @notice Initializes the factory address
     */
    constructor() {
        factory = msg.sender;
    }

    /**
     * @notice Initialize the pair with two token addresses
     * @dev Can only be called once by the factory at deployment
     * @param _token0 Address of token0
     * @param _token1 Address of token1
     */
    function initialize(address _token0, address _token1) external {
        require(msg.sender == factory, ZendexPair__Forbidden());
        token0 = _token0;
        token1 = _token1;
    }

    /**
     * @notice Mint liquidity tokens to address to
     * @dev This low-level function should be called from a contract which performs important safety checks
     * @param to Address to mint liquidity tokens to
     * @return liquidity Amount of liquidity tokens minted
     */

    function mint(address to) external nonReentrant returns (uint256 liquidity) {
        (uint112 _reserve0, uint112 _reserve1, ) = getReserves(); // gas savings
        uint256 balance0 = IERC20(token0).balanceOf(address(this));
        uint256 balance1 = IERC20(token1).balanceOf(address(this));
        uint256 amount0 = balance0 - _reserve0;
        uint256 amount1 = balance1 - _reserve1;

        bool feeOn = _mintFee(_reserve0, _reserve1);
        uint256 _totalSupply = totalSupply; // must be defined here since totalSupply can update in _mintFee
        if (_totalSupply == 0) {
            liquidity = Math.sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY;
            _mint(address(0), MINIMUM_LIQUIDITY); // permanently lock the first MINIMUM_LIQUIDITY tokens
        } else {
            liquidity = Math.min((amount0 * _totalSupply) / _reserve0, (amount1 * _totalSupply) / _reserve1);
        }
        require(liquidity != 0, ZendexPair__InsufficientLiquidityMinted());
        _mint(to, liquidity);

        _update(balance0, balance1, _reserve0, _reserve1);
        if (feeOn) kLast = uint256(reserve0) * reserve1; // reserve0 and reserve1 are up-to-date
        emit Mint(msg.sender, amount0, amount1);
    }

    /**
     * @notice Burn liquidity tokens and withdraw token0 and token1 to address to
     * @dev This low-level function should be called from a contract which performs important safety checks
     * @param to Address to withdraw token0 and token1 to
     * @return amount0  Amount of token0 withdrawn
     * @return amount1 Amount of token1 withdrawn
     */
    function burn(address to) external nonReentrant returns (uint256 amount0, uint256 amount1) {
        (uint112 _reserve0, uint112 _reserve1, ) = getReserves(); // gas savings
        address _token0 = token0; // gas savings
        address _token1 = token1; // gas savings
        uint256 balance0 = IERC20(_token0).balanceOf(address(this));
        uint256 balance1 = IERC20(_token1).balanceOf(address(this));
        uint256 liquidity = balanceOf[address(this)];

        bool feeOn = _mintFee(_reserve0, _reserve1);
        uint256 _totalSupply = totalSupply; // must be defined here since totalSupply can update in _mintFee
        amount0 = (liquidity * balance0) / _totalSupply; // using balances ensures pro-rata distribution
        amount1 = (liquidity * balance1) / _totalSupply; // using balances ensures pro-rata distribution
        require(amount0 != 0 && amount1 != 0, ZendexPair__InsufficientLiquidityBurned());
        _burn(address(this), liquidity);
        IERC20(_token0).safeTransfer(to, amount0);
        IERC20(_token1).safeTransfer(to, amount1);
        balance0 = IERC20(_token0).balanceOf(address(this));
        balance1 = IERC20(_token1).balanceOf(address(this));

        _update(balance0, balance1, _reserve0, _reserve1);
        if (feeOn) kLast = uint256(reserve0) * reserve1; // reserve0 and reserve1 are up-to-date
        emit Burn(msg.sender, amount0, amount1, to);
    }

    /**
     * @notice Swap tokens
     * @dev This low-level function should be called from a contract which performs important safety checks
     * @param amount0Out Amount of token0 to swap out
     * @param amount1Out Amount of token1 to swap out
     * @param to Address to send the output tokens to
     * @param data Data to call
     */
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external nonReentrant {
        require(amount0Out != 0 || amount1Out != 0, ZendexPair__InsufficientOutputAmount());
        (uint112 _reserve0, uint112 _reserve1, ) = getReserves(); // gas savings
        require(amount0Out < _reserve0 && amount1Out < _reserve1, ZendexPair__InsufficientLiquidity());

        uint256 balance0;
        uint256 balance1;
        {
            // scope for _token{0,1}, avoids stack too deep errors
            address _token0 = token0;
            address _token1 = token1;
            require(to != _token0 && to != _token1, ZendexPair__InvalidTo());
            if (amount0Out != 0) IERC20(_token0).safeTransfer(to, amount0Out); // optimistically transfer tokens
            if (amount1Out != 0) IERC20(_token1).safeTransfer(to, amount1Out); // optimistically transfer tokens
            if (data.length != 0) IZendexCallee(to).zendexCall(msg.sender, amount0Out, amount1Out, data);
            balance0 = IERC20(_token0).balanceOf(address(this));
            balance1 = IERC20(_token1).balanceOf(address(this));
        }
        uint256 amount0In = balance0 > _reserve0 - amount0Out ? balance0 - (_reserve0 - amount0Out) : 0;
        uint256 amount1In = balance1 > _reserve1 - amount1Out ? balance1 - (_reserve1 - amount1Out) : 0;
        require(amount0In != 0 || amount1In != 0, ZendexPair__InsufficientInputAmount());
        {
            // scope for reserve{0,1}Adjusted, avoids stack too deep errors
            // LP fee is 0.18% (18/10000), so we check: (balance * 10000 - amountIn * 18)
            uint256 balance0Adjusted = (balance0 * 10000) - (amount0In * 18);
            uint256 balance1Adjusted = (balance1 * 10000) - (amount1In * 18);
            // solhint-disable-next-line gas-strict-inequalities
            require(balance0Adjusted * balance1Adjusted >= uint256(_reserve0) * _reserve1 * 1e8, ZendexPair__K());
        }

        _update(balance0, balance1, _reserve0, _reserve1);
        emit Swap(msg.sender, amount0In, amount1In, amount0Out, amount1Out, to);
    }

    /**
     * @notice Skim excess tokens to address to
     * @dev Forces balances to match reserves
     * @param to Address to send excess tokens to
     */
    function skim(address to) external nonReentrant {
        address _token0 = token0; // gas savings
        address _token1 = token1; // gas savings
        IERC20(_token0).safeTransfer(to, IERC20(_token0).balanceOf(address(this)) - reserve0);
        IERC20(_token1).safeTransfer(to, IERC20(_token1).balanceOf(address(this)) - reserve1);
    }

    /**
     * @notice Sync reserves with actual token balances
     * @dev Forces reserves to match balances
     */
    function sync() external nonReentrant {
        _update(IERC20(token0).balanceOf(address(this)), IERC20(token1).balanceOf(address(this)), reserve0, reserve1);
    }

    /**
     * @notice Get the current reserves of token0 and token1
     * @return _reserve0 Reserve of token0
     * @return _reserve1 Reserve of token1
     * @return _blockTimestampLast Last block timestamp
     */
    function getReserves() public view returns (uint112 _reserve0, uint112 _reserve1, uint32 _blockTimestampLast) {
        _reserve0 = reserve0;
        _reserve1 = reserve1;
        _blockTimestampLast = blockTimestampLast;
    }

    /**
     * @notice Internal function to update reserves and cumulative prices
     * @dev Updates the reserves and, on the first call per block, price accumulators
     * @param balance0 Current balance of token0
     * @param balance1 Current balance of token1
     * @param _reserve0 Previous reserve of token0
     * @param _reserve1 Previous reserve of token1
     */
    function _update(uint256 balance0, uint256 balance1, uint112 _reserve0, uint112 _reserve1) private {
        // solhint-disable-next-line gas-strict-inequalities
        require(balance0 <= type(uint112).max && balance1 <= type(uint112).max, ZendexPair__Overflow());
        uint32 blockTimestamp = uint32(block.timestamp % 2 ** 32);
        unchecked {
            uint32 timeElapsed = blockTimestamp - blockTimestampLast; // overflow is desired
            if (timeElapsed > 0 && _reserve0 != 0 && _reserve1 != 0) {
                // * never overflows, and + overflow is desired
                price0CumulativeLast += uint256(UQ112x112.encode(_reserve1).uqdiv(_reserve0)) * timeElapsed;
                price1CumulativeLast += uint256(UQ112x112.encode(_reserve0).uqdiv(_reserve1)) * timeElapsed;
            }
        }
        reserve0 = uint112(balance0);
        reserve1 = uint112(balance1);
        blockTimestampLast = blockTimestamp;
        emit Sync(reserve0, reserve1);
    }

    /**
     * @notice Internal function to mint fee liquidity
     * @dev If fee is on, mints liquidity equivalent to 1/6th of the growth in sqrt(k)
     * @param _reserve0 Reserve of token0
     * @param _reserve1 Reserve of token1
     * @return feeOn True if fee is on
     */
    function _mintFee(uint112 _reserve0, uint112 _reserve1) private returns (bool feeOn) {
        address feeTo = IZendexFactory(factory).feeTo();
        feeOn = feeTo != address(0);
        uint256 _kLast = kLast; // gas savings
        if (feeOn) {
            if (_kLast != 0) {
                uint256 rootK = Math.sqrt(uint256(_reserve0) * _reserve1);
                uint256 rootKLast = Math.sqrt(_kLast);
                if (rootK > rootKLast) {
                    uint256 numerator = totalSupply * (rootK - rootKLast);
                    uint256 denominator = rootK * 5 + rootKLast;
                    uint256 liquidity = numerator / denominator;
                    if (liquidity > 0) _mint(feeTo, liquidity);
                }
            }
        } else if (_kLast != 0) {
            kLast = 0;
        }
    }
}
