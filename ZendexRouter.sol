// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IZendexFactory} from "./interfaces/IZendexFactory.sol";
import {IZendexRouter} from "./interfaces/IZendexRouter.sol";
import {IZendexPair} from "./interfaces/IZendexPair.sol";
import {IWZEN} from "./interfaces/IWZEN.sol";
import {IRewardsEngine} from "./interfaces/IRewardsEngine.sol";

/**
 * @title ZendexRouter
 * @author lumos-codes-dev
 * @notice Router contract for Zendex DEX
 */
contract ZendexRouter is Initializable, UUPSUpgradeable, AccessControlUpgradeable, IZendexRouter {
    using SafeERC20 for IERC20;

    /**
     * @notice Zendex Router Storage Layout
     * @dev This struct defines the storage layout for the router contract.
     */
    struct ZendexRouterMainStorage {
        /// @notice Address of the Zendex Factory contract
        address factory;
        /// @notice Address of the WZEN token contract
        address wzen;
        /// @notice Address of the RewardsEngine contract
        address rewardsEngine;
    }

    /**
     * @notice Zendex Router Fee Storage Layout
     * @dev This struct defines the fee structure for the router contract.
     */
    struct ZendexRouterFeeStorage {
        /// @notice Fee denominator for basis points calculations
        /// @dev 1000000 = 100% (allows for 0.0001% precision)
        uint256 feeDenominator;
        /// @notice Treasury fee
        /// @dev 250 = 0.025% (10% of total 0.25% fee)
        uint256 treasuryFee;
        /// @notice Cashback fee
        /// @dev 225 = 0.0225% (9% of total 0.25% fee)
        uint256 cashbackFee;
        /// @notice Burn fee
        /// @dev 225 = 0.0225% (9% of total 0.25% fee)
        uint256 burnFee;
        /// @notice LP rewards fee
        /// @dev 1800 = 0.18% (72% of total 0.25% fee)
        uint256 lpFee;
        /// @notice Extracted fee (sum of treasury, cashback, burn)
        /// @dev 700 = 0.07%
        uint256 extractedFee;
    }

    /// @dev Storage slot for router contract
    // keccak256(abi.encode(uint256(keccak256("zendex.router.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _ROUTER_MAIN_STORAGE_SLOT =
        0x3c9155750de24fc1f75121c2461f0300d08359c1f7c1f98234efe3f05064e000;

    /// @dev Storage slot for router contract
    // keccak256(abi.encode(uint256(keccak256("zendex.router.storage.fee")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _ROUTER_FEE_STORAGE_SLOT =
        0xc458de298cca1705799bcbcb214a13bc5718acf8adaa1c0158821e3a9ae3ba00;

    /**
     * @notice Modifier to ensure deadline is not passed
     * @param deadline The deadline timestamp
     */
    modifier ensure(uint256 deadline) {
        // solhint-disable-next-line gas-strict-inequalities
        require(deadline >= block.timestamp, ZendexRouter__Expired());
        _;
    }

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Receive function to accept native coins
     * @dev Only accepts ETH via fallback from the WZEN contract
     */
    // solhint-disable-next-line no-complex-fallback, use-natspec
    receive() external payable {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(msg.sender == $.wzen, ZendexRouter__NonWZEN());
    }

    /**
     * @notice Initializes the router with factory, WZEN, and RewardsEngine addresses
     * @param p Parameters for initialization
     */
    function initialize(InitializeParams calldata p) external initializer {
        require(
            p.admin != address(0) && p.factory != address(0) && p.wzen != address(0) && p.rewardsEngine != address(0),
            ZendexRouter__ZeroAddress()
        );

        __UUPSUpgradeable_init();
        __AccessControl_init();

        _grantRole(DEFAULT_ADMIN_ROLE, p.admin);

        ZendexRouterMainStorage storage $main = _routerMainStorage();
        $main.factory = p.factory;
        $main.wzen = p.wzen;
        $main.rewardsEngine = p.rewardsEngine;

        ZendexRouterFeeStorage storage $fee = _routerFeeStorage();
        $fee.feeDenominator = 1e6;
        $fee.treasuryFee = 250;
        $fee.cashbackFee = 225;
        $fee.burnFee = 225;
        $fee.lpFee = 1800;
        $fee.extractedFee = 700;
    }

    /**
     * @notice Add liquidity to a pair
     * @param p Parameters for adding liquidity
     * @return amountA Actual amount of tokenA added
     * @return amountB Actual amount of tokenB added
     * @return liquidity Amount of liquidity tokens minted
     */
    function addLiquidity(
        AddLiquidityParams calldata p
    ) external virtual ensure(p.deadline) returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        (amountA, amountB) = _addLiquidity(
            AddLiquidityInternalParams({
                tokenA: p.tokenA,
                tokenB: p.tokenB,
                amountADesired: p.amountADesired,
                amountBDesired: p.amountBDesired,
                amountAMin: p.amountAMin,
                amountBMin: p.amountBMin
            })
        );

        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.tokenA, p.tokenB);
        IERC20(p.tokenA).safeTransferFrom(msg.sender, pair, amountA);
        IERC20(p.tokenB).safeTransferFrom(msg.sender, pair, amountB);

        liquidity = IZendexPair(pair).mint(p.to);
    }

    /**
     * @notice Add liquidity to a pair involving WZEN
     * @param p Parameters for adding liquidity with ETH
     * @return amountToken Actual amount of the non-WZEN token added
     * @return amountETH Actual amount of WZEN added
     * @return liquidity Amount of liquidity tokens minted
     */
    function addLiquidityETH(
        AddLiquidityETHParams calldata p
    ) external payable virtual ensure(p.deadline) returns (uint256 amountToken, uint256 amountETH, uint256 liquidity) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        (amountToken, amountETH) = _addLiquidity(
            AddLiquidityInternalParams({
                tokenA: p.token,
                tokenB: $.wzen,
                amountADesired: p.amountTokenDesired,
                amountBDesired: msg.value,
                amountAMin: p.amountTokenMin,
                amountBMin: p.amountETHMin
            })
        );

        address pair = IZendexFactory($.factory).getPair(p.token, $.wzen);
        IERC20(p.token).safeTransferFrom(msg.sender, pair, amountToken);
        IWZEN($.wzen).deposit{value: amountETH}();

        require(IWZEN($.wzen).transfer(pair, amountETH), ZendexRouter__TransferFailed());
        liquidity = IZendexPair(pair).mint(p.to);
        if (msg.value > amountETH) _safeTransferETH(msg.sender, msg.value - amountETH);
    }

    /**
     * @notice Remove liquidity with permit
     * @param p Parameters for removing liquidity with permit
     * @return amountA Actual amount of tokenA
     * @return amountB Actual amount of tokenB
     */
    function removeLiquidityWithPermit(
        RemoveLiquidityWithPermitParams calldata p
    ) external virtual returns (uint256 amountA, uint256 amountB) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.tokenA, p.tokenB);
        uint256 value = p.approveMax ? type(uint256).max : p.liquidity;
        IZendexPair(pair).permit(msg.sender, address(this), value, p.deadline, p.v, p.r, p.s);
        (amountA, amountB) = removeLiquidity(
            RemoveLiquidityParams({
                tokenA: p.tokenA,
                tokenB: p.tokenB,
                liquidity: p.liquidity,
                amountAMin: p.amountAMin,
                amountBMin: p.amountBMin,
                to: p.to,
                deadline: p.deadline
            })
        );
    }

    /**
     * @notice Remove liquidity from a pair involving WZEN with permit
     * @param p Parameters for removing liquidity with permit
     * @return amountToken Actual amount of the non-WZEN token received
     * @return amountETH Actual amount of WZEN received
     */
    function removeLiquidityETHWithPermit(
        RemoveLiquidityETHWithPermitParams calldata p
    ) external virtual returns (uint256 amountToken, uint256 amountETH) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.token, $.wzen);
        uint256 value = p.approveMax ? type(uint256).max : p.liquidity;
        IZendexPair(pair).permit(msg.sender, address(this), value, p.deadline, p.v, p.r, p.s);
        (amountToken, amountETH) = removeLiquidityETH(
            RemoveLiquidityETHParams({
                token: p.token,
                liquidity: p.liquidity,
                amountTokenMin: p.amountTokenMin,
                amountETHMin: p.amountETHMin,
                to: p.to,
                deadline: p.deadline
            })
        );
    }

    /**
     * @notice Remove liquidity from a pair involving WZEN with permit, supporting fee-on-transfer tokens
     * @param p Parameters for removing liquidity with permit
     * @return amountETH Actual amount of WZEN received
     */
    function removeLiquidityETHWithPermitSupportingFeeOnTransferTokens(
        RemoveLiquidityETHWithPermitSupportingFeeOnTransferTokensParams calldata p
    ) external virtual returns (uint256 amountETH) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.token, $.wzen);
        uint256 value = p.approveMax ? type(uint256).max : p.liquidity;
        IZendexPair(pair).permit(msg.sender, address(this), value, p.deadline, p.v, p.r, p.s);
        amountETH = removeLiquidityETHSupportingFeeOnTransferTokens(
            RemoveLiquidityETHSupportingFeeOnTransferTokensParams({
                token: p.token,
                liquidity: p.liquidity,
                amountTokenMin: p.amountTokenMin,
                amountETHMin: p.amountETHMin,
                to: p.to,
                deadline: p.deadline
            })
        );
    }

    /**
     * @notice Swap exact tokens for tokens
     * @param p Parameters for the swap
     * @return amounts Array of token amounts for each hop in the swap
     */
    function swapExactTokensForTokens(
        SwapExactTokensForTokensParams calldata p
    ) external virtual ensure(p.deadline) returns (uint256[] memory amounts) {
        IERC20(p.path[0]).safeTransferFrom(msg.sender, address(this), p.amountIn);

        uint256 amountToPair = _distributeFees(p.path[0], p.to, p.amountIn);
        amounts = _getAmountsOut(amountToPair, p.path);
        // solhint-disable-next-line gas-strict-inequalities
        require(amounts[amounts.length - 1] >= p.amountOutMin, ZendexRouter__InsufficientOutputAmount());

        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        IERC20(p.path[0]).safeTransfer(pair, amounts[0]);
        _swap(amounts, p.path, p.to);
    }

    /**
     * @notice Swap tokens for exact tokens
     * @param p Parameters for the swap
     * @return amounts Array of token amounts for each hop in the swap
     */
    function swapTokensForExactTokens(
        SwapTokensForExactTokensParams calldata p
    ) external virtual ensure(p.deadline) returns (uint256[] memory amounts) {
        amounts = _getAmountsIn(p.amountOut, p.path);
        uint256 totalAmountIn = _calculateTotalAmountIn(amounts[0]);
        // solhint-disable-next-line gas-strict-inequalities
        require(totalAmountIn <= p.amountInMax, ZendexRouter__ExcessiveInputAmount());

        IERC20(p.path[0]).safeTransferFrom(msg.sender, address(this), totalAmountIn);
        uint256 amountToPair = _distributeFees(p.path[0], p.to, totalAmountIn);
        // solhint-disable-next-line gas-strict-inequalities
        require(amountToPair >= amounts[0], ZendexRouter__InsufficientAmountAfterFees());
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        IERC20(p.path[0]).safeTransfer(pair, amounts[0]);

        _swap(amounts, p.path, p.to);
    }

    /**
     * @notice Swap exact ETH for tokens
     * @param p Parameters for the swap
     * @return amounts Array of token amounts for each hop in the swap
     */
    function swapExactETHForTokens(
        SwapExactETHForTokensParams calldata p
    ) external payable virtual ensure(p.deadline) returns (uint256[] memory amounts) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(p.path[0] == $.wzen, ZendexRouter__InvalidPath());

        IWZEN($.wzen).deposit{value: msg.value}();
        uint256 amountToPair = _distributeFees($.wzen, p.to, msg.value);
        amounts = _getAmountsOut(amountToPair, p.path);
        //solhint-disable-next-line gas-strict-inequalities
        require(amounts[amounts.length - 1] >= p.amountOutMin, ZendexRouter__InsufficientOutputAmount());

        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        require(IWZEN($.wzen).transfer(pair, amounts[0]), ZendexRouter__TransferFailed());
        _swap(amounts, p.path, p.to);
    }

    /**
     * @notice Swap tokens for exact ETH
     * @param p Parameters for the swap
     * @return amounts Array of token amounts for each hop in the swap
     */
    function swapTokensForExactETH(
        SwapTokensForExactETHParams calldata p
    ) external virtual ensure(p.deadline) returns (uint256[] memory amounts) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(p.path[p.path.length - 1] == $.wzen, ZendexRouter__InvalidPath());
        amounts = _getAmountsIn(p.amountOut, p.path);
        uint256 totalAmountIn = _calculateTotalAmountIn(amounts[0]);
        // solhint-disable-next-line gas-strict-inequalities
        require(totalAmountIn <= p.amountInMax, ZendexRouter__ExcessiveInputAmount());

        IERC20(p.path[0]).safeTransferFrom(msg.sender, address(this), totalAmountIn);
        uint256 amountToPair = _distributeFees(p.path[0], p.to, totalAmountIn);
        // solhint-disable-next-line gas-strict-inequalities
        require(amountToPair >= amounts[0], ZendexRouter__InsufficientAmountAfterFees());

        // Transfer to pair
        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        IERC20(p.path[0]).safeTransfer(pair, amounts[0]);

        _swap(amounts, p.path, address(this));
        IWZEN($.wzen).withdraw(amounts[amounts.length - 1]);
        _safeTransferETH(p.to, amounts[amounts.length - 1]);
    }

    /**
     * @notice Swap exact tokens for ETH
     * @param p Parameters for the swap
     * @return amounts Array of token amounts for each hop in the swap
     */
    function swapExactTokensForETH(
        SwapExactTokensForETHParams calldata p
    ) external virtual ensure(p.deadline) returns (uint256[] memory amounts) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(p.path[p.path.length - 1] == $.wzen, ZendexRouter__InvalidPath());
        IERC20(p.path[0]).safeTransferFrom(msg.sender, address(this), p.amountIn);
        uint256 amountToPair = _distributeFees(p.path[0], p.to, p.amountIn);
        amounts = _getAmountsOut(amountToPair, p.path);
        // solhint-disable-next-line gas-strict-inequalities
        require(amounts[amounts.length - 1] >= p.amountOutMin, ZendexRouter__InsufficientOutputAmount());

        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        IERC20(p.path[0]).safeTransfer(pair, amounts[0]);
        _swap(amounts, p.path, address(this));
        IWZEN($.wzen).withdraw(amounts[amounts.length - 1]);
        _safeTransferETH(p.to, amounts[amounts.length - 1]);
    }

    /**
     * @notice Swap ETH for exact tokens
     * @param p Parameters for the swap
     * @return amounts Array of token amounts for each hop in the swap
     */
    function swapETHForExactTokens(
        SwapETHForExactTokensParams calldata p
    ) external payable virtual ensure(p.deadline) returns (uint256[] memory amounts) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(p.path[0] == $.wzen, ZendexRouter__InvalidPath());
        amounts = _getAmountsIn(p.amountOut, p.path);

        uint256 totalAmountIn = _calculateTotalAmountIn(amounts[0]);
        // solhint-disable-next-line gas-strict-inequalities
        require(totalAmountIn <= msg.value, ZendexRouter__ExcessiveInputAmount());

        IWZEN($.wzen).deposit{value: totalAmountIn}();

        uint256 amountToPair = _distributeFees($.wzen, p.to, totalAmountIn);
        // solhint-disable-next-line gas-strict-inequalities
        require(amountToPair >= amounts[0], ZendexRouter__InsufficientAmountAfterFees());

        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        require(IWZEN($.wzen).transfer(pair, amounts[0]), ZendexRouter__TransferFailed());
        _swap(amounts, p.path, p.to);

        if (msg.value > totalAmountIn) _safeTransferETH(msg.sender, msg.value - totalAmountIn);
    }

    /**
     * @notice Swap exact tokens for tokens supporting fee-on-transfer tokens
     * @param p Parameters for the swap
     */
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        SwapExactTokensForTokensSupportingFeeOnTransferTokensParams calldata p
    ) external virtual ensure(p.deadline) {
        uint256 inputBalanceBefore = IERC20(p.path[0]).balanceOf(address(this));
        IERC20(p.path[0]).safeTransferFrom(msg.sender, address(this), p.amountIn);
        uint256 actualReceived = IERC20(p.path[0]).balanceOf(address(this)) - inputBalanceBefore;
        uint256 amountToPair = _distributeFees(p.path[0], p.to, actualReceived);

        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        IERC20(p.path[0]).safeTransfer(pair, amountToPair);

        uint256 balanceBefore = IERC20(p.path[p.path.length - 1]).balanceOf(p.to);
        _swapSupportingFeeOnTransferTokens(p.path, p.to);
        require(
            // solhint-disable-next-line gas-strict-inequalities
            IERC20(p.path[p.path.length - 1]).balanceOf(p.to) - balanceBefore >= p.amountOutMin,
            ZendexRouter__InsufficientOutputAmount()
        );
    }

    /**
     * @notice Swap exact ETH for tokens supporting fee-on-transfer tokens
     * @param p Parameters for the swap
     */
    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        SwapExactETHForTokensSupportingFeeOnTransferTokensParams calldata p
    ) external payable virtual ensure(p.deadline) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(p.path[0] == $.wzen, ZendexRouter__InvalidPath());

        uint256 wzenBalanceBefore = IERC20($.wzen).balanceOf(address(this));
        IWZEN($.wzen).deposit{value: msg.value}();
        uint256 actualReceived = IERC20($.wzen).balanceOf(address(this)) - wzenBalanceBefore;

        uint256 amountToPair = _distributeFees($.wzen, p.to, actualReceived);
        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        require(IWZEN($.wzen).transfer(pair, amountToPair), ZendexRouter__TransferFailed());

        uint256 balanceBefore = IERC20(p.path[p.path.length - 1]).balanceOf(p.to);
        _swapSupportingFeeOnTransferTokens(p.path, p.to);
        require(
            // solhint-disable-next-line gas-strict-inequalities
            IERC20(p.path[p.path.length - 1]).balanceOf(p.to) - balanceBefore >= p.amountOutMin,
            ZendexRouter__InsufficientOutputAmount()
        );
    }

    /**
     * @notice Swap exact tokens for ETH supporting fee-on-transfer tokens
     * @param p Parameters for the swap
     */
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        SwapExactTokensForETHSupportingFeeOnTransferTokensParams calldata p
    ) external virtual ensure(p.deadline) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        require(p.path[p.path.length - 1] == $.wzen, ZendexRouter__InvalidPath());

        uint256 inputBalanceBefore = IERC20(p.path[0]).balanceOf(address(this));
        IERC20(p.path[0]).safeTransferFrom(msg.sender, address(this), p.amountIn);
        uint256 actualReceived = IERC20(p.path[0]).balanceOf(address(this)) - inputBalanceBefore;

        uint256 amountToPair = _distributeFees(p.path[0], p.to, actualReceived);
        address pair = IZendexFactory($.factory).getPair(p.path[0], p.path[1]);
        IERC20(p.path[0]).safeTransfer(pair, amountToPair);
        _swapSupportingFeeOnTransferTokens(p.path, address(this));
        uint256 amountOut = IERC20($.wzen).balanceOf(address(this));
        // solhint-disable-next-line gas-strict-inequalities
        require(amountOut >= p.amountOutMin, ZendexRouter__InsufficientOutputAmount());
        IWZEN($.wzen).withdraw(amountOut);
        _safeTransferETH(p.to, amountOut);
    }

    /**
     * @notice Returns the address of the WZEN token contract
     * @return Address of the WZEN token contract
     */
    function wzen() external view returns (address) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        return $.wzen;
    }

    /**
     * @notice Returns the address of the Zendex Factory contract
     * @return Address of the Zendex Factory contract
     */
    function factory() external view returns (address) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        return $.factory;
    }

    /**
     * @notice Remove liquidity from a pair
     * @param p Parameters for removing liquidity
     * @return amountA Actual amount of tokenA received
     * @return amountB Actual amount of tokenB received
     */
    function removeLiquidity(
        RemoveLiquidityParams memory p
    ) public virtual ensure(p.deadline) returns (uint256 amountA, uint256 amountB) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        address pair = IZendexFactory($.factory).getPair(p.tokenA, p.tokenB);
        IZendexPair(pair).transferFrom(msg.sender, pair, p.liquidity); // send liquidity to pair
        (uint256 amount0, uint256 amount1) = IZendexPair(pair).burn(p.to);
        (address token0, ) = _sortTokens(p.tokenA, p.tokenB);
        (amountA, amountB) = p.tokenA == token0 ? (amount0, amount1) : (amount1, amount0);
        // solhint-disable-next-line gas-strict-inequalities
        require(amountA >= p.amountAMin, ZendexRouter__InsufficientAAmount());
        // solhint-disable-next-line gas-strict-inequalities
        require(amountB >= p.amountBMin, ZendexRouter__InsufficientBAmount());
    }

    /**
     * @notice Remove liquidity from a pair involving WZEN
     * @param p Parameters for removing liquidity with ETH
     * @return amountToken Actual amount of the non-WZEN token received
     * @return amountETH Actual amount of WZEN received
     */
    function removeLiquidityETH(
        RemoveLiquidityETHParams memory p
    ) public virtual ensure(p.deadline) returns (uint256 amountToken, uint256 amountETH) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        (amountToken, amountETH) = removeLiquidity(
            RemoveLiquidityParams({
                tokenA: p.token,
                tokenB: $.wzen,
                liquidity: p.liquidity,
                amountAMin: p.amountTokenMin,
                amountBMin: p.amountETHMin,
                to: address(this),
                deadline: p.deadline
            })
        );
        IERC20(p.token).safeTransfer(p.to, amountToken);
        IWZEN($.wzen).withdraw(amountETH);
        _safeTransferETH(p.to, amountETH);
    }

    /**
     * @notice Remove liquidity from a pair involving WZEN, supporting fee-on-transfer tokens
     * @param p Parameters for removing liquidity with fee-on-transfer tokens
     * @return amountETH Actual amount of WZEN received
     */
    function removeLiquidityETHSupportingFeeOnTransferTokens(
        RemoveLiquidityETHSupportingFeeOnTransferTokensParams memory p
    ) public virtual ensure(p.deadline) returns (uint256 amountETH) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        (, amountETH) = removeLiquidity(
            RemoveLiquidityParams({
                tokenA: p.token,
                tokenB: $.wzen,
                liquidity: p.liquidity,
                amountAMin: p.amountTokenMin,
                amountBMin: p.amountETHMin,
                to: address(this),
                deadline: p.deadline
            })
        );
        IERC20(p.token).safeTransfer(p.to, IERC20(p.token).balanceOf(address(this)));
        IWZEN($.wzen).withdraw(amountETH);
        _safeTransferETH(p.to, amountETH);
    }

    /**
     * @notice Given an input amount of an asset and a swap path, returns the output amounts of each hop in the path
     * @param amountIn Amount of input asset
     * @param path Array of token addresses representing the swap path
     * @return amounts Array of token amounts for each hop in the swap
     */
    function getAmountsOut(
        uint256 amountIn,
        address[] memory path
    ) public view virtual returns (uint256[] memory amounts) {
        return _getAmountsOut(amountIn, path);
    }

    /**
     * @notice Given an output amount of an asset and a swap path, returns the input amounts of each hop in the path
     * @param amountOut Amount of output asset
     * @param path Array of token addresses representing the swap path
     * @return amounts Array of token amounts for each hop in the swap
     */
    function getAmountsIn(
        uint256 amountOut,
        address[] memory path
    ) public view virtual returns (uint256[] memory amounts) {
        amounts = _getAmountsIn(amountOut, path);
        amounts[0] = _calculateTotalAmountIn(amounts[0]);
    }

    /**
     * @notice Given an input amount of an asset and pair reserves, returns the maximum output amount of the other asset
     * @param amountIn Amount of input asset
     * @param reserveIn Reserve of input asset in the pair
     * @param reserveOut Reserve of output asset in the pair
     * @return amountOut Maximum output amount of the other asset
     */
    function getAmountOut(
        uint256 amountIn,
        uint256 reserveIn,
        uint256 reserveOut
    ) public view virtual returns (uint256 amountOut) {
        return _getAmountOut(amountIn, reserveIn, reserveOut);
    }

    /**
     * @notice Given an output amount of an asset and pair reserves, returns a required input amount of the other asset
     * @param amountOut Amount of output asset
     * @param reserveIn Reserve of input asset in the pair
     * @param reserveOut Reserve of output asset in the pair
     * @return amountIn Required input amount of the other asset
     */
    function getAmountIn(
        uint256 amountOut,
        uint256 reserveIn,
        uint256 reserveOut
    ) public view virtual returns (uint256 amountIn) {
        return _getAmountIn(amountOut, reserveIn, reserveOut);
    }

    /**
     * @notice Given some amount of an asset and pair reserves, returns an equivalent amount of the other asset
     * @param amountA Amount of asset A
     * @param reserveA Reserve of asset A in the pair
     * @param reserveB Reserve of asset B in the pair
     * @return amountB Equivalent amount of asset B
     */
    function quote(uint256 amountA, uint256 reserveA, uint256 reserveB) public pure virtual returns (uint256 amountB) {
        return _quote(amountA, reserveA, reserveB);
    }

    /**
     * @notice Internal function to perform token swaps
     * @param amounts Array of token amounts for each hop in the swap
     * @param path Array of token addresses representing the swap path
     * @param _to Address to receive the output tokens
     */
    function _swap(uint256[] memory amounts, address[] memory path, address _to) internal virtual {
        for (uint256 i; i < path.length - 1; ++i) {
            (address input, address output) = (path[i], path[i + 1]);
            (address token0, ) = _sortTokens(input, output);
            uint256 amountOut = amounts[i + 1];
            (uint256 amount0Out, uint256 amount1Out) = input == token0
                ? (uint256(0), amountOut)
                : (amountOut, uint256(0));
            ZendexRouterMainStorage storage $ = _routerMainStorage();
            address to = i < path.length - 2 ? IZendexFactory($.factory).getPair(output, path[i + 2]) : _to;

            address pair = IZendexFactory($.factory).getPair(input, output);
            IZendexPair(pair).swap(amount0Out, amount1Out, to, new bytes(0));
        }
    }

    /**
     * @notice Internal function to perform token swaps supporting fee-on-transfer tokens
     * @param path Array of token addresses representing the swap path
     * @param _to Address to receive the output tokens
     */
    function _swapSupportingFeeOnTransferTokens(address[] memory path, address _to) internal virtual {
        for (uint256 i; i < path.length - 1; ++i) {
            (address input, address output) = (path[i], path[i + 1]);
            (address token0, ) = _sortTokens(input, output);
            ZendexRouterMainStorage storage $ = _routerMainStorage();
            IZendexPair pair = IZendexPair(IZendexFactory($.factory).getPair(input, output));
            uint256 amountInput;
            uint256 amountOutput;
            {
                // scope to avoid stack too deep errors
                (uint256 reserve0, uint256 reserve1, ) = pair.getReserves();
                (uint256 reserveInput, uint256 reserveOutput) = input == token0
                    ? (reserve0, reserve1)
                    : (reserve1, reserve0);
                amountInput = IERC20(input).balanceOf(address(pair)) - reserveInput;
                amountOutput = _getAmountOut(amountInput, reserveInput, reserveOutput);
            }
            (uint256 amount0Out, uint256 amount1Out) = input == token0
                ? (uint256(0), amountOutput)
                : (amountOutput, uint256(0));
            address to = i < path.length - 2 ? IZendexFactory($.factory).getPair(output, path[i + 2]) : _to;
            pair.swap(amount0Out, amount1Out, to, new bytes(0));
        }
    }

    /**
     * @notice Internal function to safely transfer native coins
     * @param to The recipient address
     * @param value The amount to transfer
     */
    function _safeTransferETH(address to, uint256 value) internal {
        (bool success, ) = to.call{value: value}("");
        require(success, ZendexRouter__TransferFailed());
    }

    /**
     * @notice Extracts and distributes fees on swaps
     * @dev 0.07% of amountIn is distributed as fees (0.025% treasury, 0.0225% cashback, 0.0225% burn)
     * @dev RewardsEngine is exempt from fees to prevent recursive fee accumulation
     * @param token Address of the token
     * @param trader Address of the trader/user
     * @param amountIn The input amount from which fees are extracted
     * @return amountToPair The amount remaining after fee distribution to be used for pairing
     */
    function _distributeFees(address token, address trader, uint256 amountIn) internal returns (uint256 amountToPair) {
        ZendexRouterMainStorage storage $main = _routerMainStorage();
        if (msg.sender == $main.rewardsEngine) {
            return amountIn;
        }

        ZendexRouterFeeStorage storage $fee = _routerFeeStorage();
        uint256 treasuryFee = (amountIn * $fee.treasuryFee) / $fee.feeDenominator;
        uint256 cashbackFee = (amountIn * $fee.cashbackFee) / $fee.feeDenominator;
        uint256 burnFee = (amountIn * $fee.burnFee) / $fee.feeDenominator;
        uint256 totalFees = treasuryFee + cashbackFee + burnFee;

        if (totalFees == 0) {
            return amountIn;
        }

        IERC20(token).forceApprove($main.rewardsEngine, totalFees);
        IRewardsEngine($main.rewardsEngine).depositFees(token, trader, treasuryFee, cashbackFee, burnFee);

        return amountIn - totalFees;
    }

    /**
     * @notice Internal function to add liquidity to a pair
     * @param p Parameters for adding liquidity
     * @return amountA Actual amount of tokenA added
     * @return amountB Actual amount of tokenB added
     */
    function _addLiquidity(
        AddLiquidityInternalParams memory p
    ) internal virtual returns (uint256 amountA, uint256 amountB) {
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        if (IZendexFactory($.factory).getPair(p.tokenA, p.tokenB) == address(0)) {
            IZendexFactory($.factory).createPair(p.tokenA, p.tokenB);
        }

        (uint256 reserveA, uint256 reserveB) = _getReserves(p.tokenA, p.tokenB);
        if (reserveA == 0 && reserveB == 0) {
            (amountA, amountB) = (p.amountADesired, p.amountBDesired);
        } else {
            uint256 amountBOptimal = _quote(p.amountADesired, reserveA, reserveB);
            // solhint-disable-next-line gas-strict-inequalities
            if (amountBOptimal <= p.amountBDesired) {
                // solhint-disable-next-line gas-strict-inequalities
                require(amountBOptimal >= p.amountBMin, ZendexRouter__InsufficientBAmount());
                (amountA, amountB) = (p.amountADesired, amountBOptimal);
            } else {
                uint256 amountAOptimal = _quote(p.amountBDesired, reserveB, reserveA);
                // solhint-disable-next-line gas-strict-inequalities
                require(amountAOptimal <= p.amountADesired, ZendexRouter__DesiredAmountLessThanOptimal());
                // solhint-disable-next-line gas-strict-inequalities
                require(amountAOptimal >= p.amountAMin, ZendexRouter__InsufficientAAmount());
                (amountA, amountB) = (amountAOptimal, p.amountBDesired);
            }
        }
    }

    /**
     * @notice Authorizes contract upgrade
     * @dev Only account with DEFAULT_ADMIN_ROLE can upgrade
     * @param newImplementation The new implementation address
     */
    function _authorizeUpgrade(
        address newImplementation
    )
        internal
        override
        onlyRole(DEFAULT_ADMIN_ROLE) // solhint-disable-next-line no-empty-blocks
    {}

    /**
     * @notice Fetch reserves for a token pair from the factory
     * @param tokenA Address of token A
     * @param tokenB Address of token B
     * @return reserveA Reserve of token A
     * @return reserveB Reserve of token B
     */
    function _getReserves(address tokenA, address tokenB) internal view returns (uint256 reserveA, uint256 reserveB) {
        (address token0, ) = _sortTokens(tokenA, tokenB);
        ZendexRouterMainStorage storage $ = _routerMainStorage();
        (uint256 reserve0, uint256 reserve1, ) = IZendexPair(IZendexFactory($.factory).getPair(tokenA, tokenB))
            .getReserves();
        (reserveA, reserveB) = tokenA == token0 ? (reserve0, reserve1) : (reserve1, reserve0);
    }

    /**
     * @notice Performs chained getAmountOut calculations on any number of pairs
     * @param amountIn The initial input amount
     * @param path An array of token addresses representing the swap path
     * @return amounts An array of output amounts for each token in the path
     */
    function _getAmountsOut(uint256 amountIn, address[] memory path) internal view returns (uint256[] memory amounts) {
        // solhint-disable-next-line gas-strict-inequalities
        require(path.length >= 2, ZendexRouter__InvalidPath());
        amounts = new uint256[](path.length);
        amounts[0] = amountIn;
        for (uint256 i; i < path.length - 1; ++i) {
            (uint256 reserveIn, uint256 reserveOut) = _getReserves(path[i], path[i + 1]);
            amounts[i + 1] = _getAmountOut(amounts[i], reserveIn, reserveOut);
        }
    }

    /**
     * @notice Performs chained getAmountIn calculations on any number of pairs
     * @param amountOut The desired final output amount
     * @param path An array of token addresses representing the swap path
     * @return amounts An array of input amounts for each token in the path
     */
    function _getAmountsIn(uint256 amountOut, address[] memory path) internal view returns (uint256[] memory amounts) {
        // solhint-disable-next-line gas-strict-inequalities
        require(path.length >= 2, ZendexRouter__InvalidPath());
        amounts = new uint256[](path.length);
        amounts[amounts.length - 1] = amountOut;
        for (uint256 i = path.length - 1; i > 0; --i) {
            (uint256 reserveIn, uint256 reserveOut) = _getReserves(path[i - 1], path[i]);
            amounts[i - 1] = _getAmountIn(amounts[i], reserveIn, reserveOut);
        }
    }

    /**
     * @notice Given an input amount of an asset and pair reserves, returns the maximum output amount of the other asset
     * @dev Accounts for 0.25% fee (25 basis points) where 72% of fee stays in pool
     * @param amountIn The input amount of asset
     * @param reserveIn The reserve of the input asset in the pair
     * @param reserveOut The reserve of the output asset in the pair
     * @return amountOut The maximum output amount of the other asset
     */
    function _getAmountOut(
        uint256 amountIn,
        uint256 reserveIn,
        uint256 reserveOut
    ) internal view returns (uint256 amountOut) {
        require(amountIn != 0, ZendexRouter__InsufficientInputAmount());
        require(reserveIn != 0 && reserveOut != 0, ZendexRouter__InsufficientLiquidity());

        ZendexRouterFeeStorage storage $ = _routerFeeStorage();
        uint256 amountInWithFee = amountIn * ($.feeDenominator - $.lpFee);
        uint256 denominator = reserveIn * $.feeDenominator + amountInWithFee;
        amountOut = (amountInWithFee * reserveOut) / denominator;
    }

    /**
     * @notice Given an output amount of an asset and pair reserves, returns a required input amount of the other asset
     * @dev Accounts for 0.25% fee (25 basis points) where 72% of fee stays in pool
     * @param amountOut The desired output amount of asset
     * @param reserveIn The reserve of the input asset in the pair
     * @param reserveOut The reserve of the output asset in the pair
     * @return amountIn The required input amount of the other asset
     */
    function _getAmountIn(
        uint256 amountOut,
        uint256 reserveIn,
        uint256 reserveOut
    ) internal view returns (uint256 amountIn) {
        require(amountOut != 0, ZendexRouter__InsufficientOutputAmount());
        require(reserveIn != 0 && reserveOut != 0, ZendexRouter__InsufficientLiquidity());

        ZendexRouterFeeStorage storage $ = _routerFeeStorage();
        uint256 numerator = reserveIn * amountOut * $.feeDenominator;
        uint256 denominator = (reserveOut - amountOut) * ($.feeDenominator - $.lpFee);
        amountIn = (numerator / denominator) + 1;
    }

    /**
     * @notice Calculate total amount needed including extracted fees
     * @param amountNeeded The amount needed after fee extraction
     * @return totalAmount The total amount including fees
     */
    function _calculateTotalAmountIn(uint256 amountNeeded) internal view returns (uint256 totalAmount) {
        ZendexRouterMainStorage storage $main = _routerMainStorage();
        if (msg.sender == $main.rewardsEngine) {
            return amountNeeded;
        }

        ZendexRouterFeeStorage storage $fee = _routerFeeStorage();
        uint256 denominator = $fee.feeDenominator - $fee.extractedFee;
        uint256 estimate = (amountNeeded * $fee.feeDenominator + denominator - 1) / denominator;

        // Adjust within a small window to remove rounding slack from per-fee floors.
        for (uint256 i; i < 5; ++i) {
            if (estimate < i) break;
            uint256 candidate = estimate - i;
            uint256 treasuryFee = (candidate * $fee.treasuryFee) / $fee.feeDenominator;
            uint256 cashbackFee = (candidate * $fee.cashbackFee) / $fee.feeDenominator;
            uint256 burnFee = (candidate * $fee.burnFee) / $fee.feeDenominator;
            uint256 amountToPair = candidate - (treasuryFee + cashbackFee + burnFee);
            if (amountToPair == amountNeeded) {
                return candidate;
            }
        }

        return estimate;
    }

    /**
     * @notice Accessor for router main storage
     * @return $ The router main storage struct
     */
    // solhint-disable-next-line use-natspec
    function _routerMainStorage() internal pure returns (ZendexRouterMainStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _ROUTER_MAIN_STORAGE_SLOT
        }
    }

    /**
     * @notice Accessor for router fee storage
     * @return $ The router fee storage struct
     */
    // solhint-disable-next-line use-natspec
    function _routerFeeStorage() internal pure returns (ZendexRouterFeeStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _ROUTER_FEE_STORAGE_SLOT
        }
    }

    /**
     * @notice Given some amount of an asset and pair reserves, returns an equivalent amount of the other asset
     * @param amountA The amount of asset A
     * @param reserveA The reserve of asset A in the pair
     * @param reserveB The reserve of asset B in the pair
     * @return amountB The equivalent amount of asset B
     */
    function _quote(uint256 amountA, uint256 reserveA, uint256 reserveB) internal pure returns (uint256 amountB) {
        require(amountA != 0, ZendexRouter__InsufficientAmount());
        require(reserveA != 0 && reserveB != 0, ZendexRouter__InsufficientLiquidity());
        amountB = (amountA * reserveB) / reserveA;
    }

    /**
     * @notice Sort two token addresses
     * @dev Reverts if the addresses are identical or if any address is zero
     * @param tokenA Address of token A
     * @param tokenB Address of token B
     * @return token0 The smaller address
     * @return token1 The larger address
     */
    function _sortTokens(address tokenA, address tokenB) internal pure returns (address token0, address token1) {
        require(tokenA != tokenB, ZendexRouter__IdenticalAddresses());
        (token0, token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(token0 != address(0), ZendexRouter__ZeroAddress());
    }
}
