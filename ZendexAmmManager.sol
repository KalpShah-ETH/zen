// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {BaseManager} from "./BaseManager.sol";

import {IZendexRouter as IRouter} from "./interfaces/IZendexRouter.sol";
import {IZendexPair as IPair} from "./interfaces/IZendexPair.sol";
import {IZendexFactory as IFactory} from "./interfaces/IZendexFactory.sol";

import {IZendexVault as IVault} from "./interfaces/IZendexVault.sol";
import {IZendexVerifierHub as IVerifierHub} from "./interfaces/IZendexVerifierHub.sol";
import {IZendexAmmManager} from "./interfaces/IZendexAmmManager.sol";

/**
 * @title Zendex AMM Manager
 * @author lumos-codes-dev
 * @notice This contract manages the addition, removal of liquidity, swaps and limit orders with zero-knowledge proofs.
 */
contract ZendexAmmManager is Initializable, BaseManager, ReentrancyGuardUpgradeable, IZendexAmmManager {
    using SafeERC20 for IERC20;

    /**
     * @notice Zendex AMM Manager Storage Layout
     * @dev This struct defines the storage layout for the AMM manager contract.
     */
    struct ZendexAmmManagerStorage {
        /// @notice Zendex Router contract
        IRouter router;
        /// @notice Zendex Vault contract
        IVault vault;
    }

    /**
     * @dev Struct to hold AMM proof data
     * @param inclusion Inclusion proof data
     * @param action Action proof data
     */
    struct AmmProofData {
        ProofData inclusion;
        ProofData action;
    }

    /// @notice Basis points denominator for slippage calculations
    uint256 public constant BASIS_POINTS = 10000;

    /// @notice Maximum allowed slippage in basis points (e.g., 500 = 5%)
    uint256 public constant MAX_SLIPPAGE_BASIS_POINTS = 500;

    /// @dev Storage slot for AMM manager contract
    // keccak256(abi.encode(uint256(keccak256("zendex.amm.manager.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _AMM_MANAGER_STORAGE_SLOT =
        0x22e7fd512cf7b3b0e423df058e71ffe6973f4140e4745283c67198937630c200;

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Initializes the ZendexManager contract
     * @param p Parameters for initializing the ZendexManager contract
     */
    function initialize(InitializeParams calldata p) external initializer {
        require(
            p.admin != address(0) &&
                p.router != address(0) &&
                p.vault != address(0) &&
                p.verifierHub != address(0) &&
                p.tree != address(0),
            BaseManager__ZeroAddress()
        );

        __BaseManager_init(p.admin, p.verifierHub, p.tree);
        __ReentrancyGuard_init();

        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        $.router = IRouter(p.router);
        $.vault = IVault(p.vault);
    }

    /**
     * @notice Adds liquidity with a zero-knowledge proof.
     * @param data The inclusion and action proof data:
     *        - inclusion: Inclusion proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     *        - action: Liquidity proof and public inputs:
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = slippage (Field)
     *        [3] = deadline (Field)
     *        [4] = nullifier (Field)
     *        [5] = liquidity_commitment (Field)
     *        [6] = tag (Field)
     *        [7] = dust_recipient (Field)
     */
    function addLiquidity(AmmProofData calldata data) external nonReentrant {
        _verifyProof(data.inclusion, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(data.action, IVerifierHub.VerifierType.ADD_LIQUIDITY);

        InclusionParams memory ip = _parseInclusionInputs(data.inclusion.publicInputs);
        AddLiquidityParams memory ap = _parseAddLiquidityInputs(data.action.publicInputs);

        _validateTags(ap.tag, ip.tag);
        _validateNullifier(ap.nullifier);
        _validateTree(ip.depth, ip.root, ip.epochId);

        _validateZenPair(ap.tokenA, ap.tokenB);
        _validateSlippage(ap.slippage);
        _validateRecipient(ap.dustRecipient);

        _consume(ap.nullifier);
        _insert(ap.liquidityCommitment);

        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        $.vault.release(ap.tokenA, address(this), ap.amount);

        uint256 lpAmount = _executeAddLiquidity(
            AddLiquidityExecParams({
                tokenA: ap.tokenA,
                tokenB: ap.tokenB,
                amount: ap.amount,
                slippage: ap.slippage,
                deadline: ap.deadline,
                dustRecipient: ap.dustRecipient
            })
        );

        ZendexBaseManagerStorage storage $base = _baseManagerStorage();
        $base.tree.trackPosition(ap.liquidityCommitment, lpAmount);
    }

    /**
     * @notice Removes liquidity with a zero-knowledge proof.
     * @param data The inclusion and action proof data:
     *        - inclusion: Inclusion proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     *        - action: Liquidity proof and public inputs:
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = slippage (Field)
     *        [3] = deadline (Field)
     *        [4] = liquidity_nullifier (Field)
     *        [5] = liquidity_commitment (Field)
     *        [6] = tag (Field)
     *        [7] = recipient (Field)
     */
    function removeLiquidity(AmmProofData calldata data) external nonReentrant {
        _verifyProof(data.inclusion, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(data.action, IVerifierHub.VerifierType.REMOVE_LIQUIDITY);

        InclusionParams memory ip = _parseInclusionInputs(data.inclusion.publicInputs);
        RemoveLiquidityParams memory rp = _parseRemoveLiquidityInputs(data.action.publicInputs);

        _validateTags(rp.tag, ip.tag);
        _validateTree(ip.depth, ip.root, ip.epochId);
        _validateNullifier(rp.liquidityNullifier);

        _validateZenPair(rp.tokenA, rp.tokenB);
        _validateSlippage(rp.slippage);
        _validateRecipient(rp.recipient);

        _consume(rp.liquidityNullifier);

        ZendexBaseManagerStorage storage $base = _baseManagerStorage();
        uint256 lpAmount = $base.tree.liquidityPositions(rp.liquidityCommitment);

        _executeRemoveLiquidity(
            RemoveLiquidityExecParams({
                tokenA: rp.tokenA,
                tokenB: rp.tokenB,
                lpAmount: lpAmount,
                slippage: rp.slippage,
                deadline: rp.deadline,
                recipient: rp.recipient
            })
        );

        $base.tree.removePosition(rp.liquidityCommitment);
    }

    /**
     * @notice Swaps tokens with a zero-knowledge proof and creates a swap commitment for the output asset
     * as a new deposit commitment in the Merkle tree.
     * @param data The inclusion and action proof data:
     *        - inclusion: Inclusion proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     *        - action: Swap proof and public inputs:
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = output_asset_id (Field)
     *        [3] = output_amount (Field)
     *        [4] = deadline (Field)
     *        [5] = nullifier (Field)
     *        [6] = swap_commitment (Field)
     *        [7] = tag (Field)
     *        [8] = dust_recipient (Field)
     */
    function swap(AmmProofData calldata data) external nonReentrant {
        _verifyProof(data.inclusion, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(data.action, IVerifierHub.VerifierType.SWAP);

        InclusionParams memory ip = _parseInclusionInputs(data.inclusion.publicInputs);
        SwapParams memory sp = _parseSwapInputs(data.action.publicInputs);

        _validateTags(sp.tag, ip.tag);
        _validateNullifier(sp.nullifier);
        _validateTree(ip.depth, ip.root, ip.epochId);

        _validateZenPair(sp.tokenA, sp.tokenB);
        _validateRecipient(sp.dustRecipient);

        _consume(sp.nullifier);
        _insert(sp.swapCommitment);

        _executeSwap(
            SwapExecParams({
                tokenA: sp.tokenA,
                tokenB: sp.tokenB,
                amountA: sp.amountA,
                amountB: sp.amountB,
                deadline: sp.deadline,
                dustRecipient: sp.dustRecipient
            })
        );
    }

    /**
     * @notice Gets the router address
     * @return The router contract address
     */
    function router() external view returns (address) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        return address($.router);
    }

    /**
     * @notice Gets the vault address
     * @return The vault contract address
     */
    function vault() external view returns (address) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        return address($.vault);
    }

    /**
     * @notice Executes the liquidity addition
     * @param p The parameters for executing the liquidity addition
     * @return lpAmount The amount of LP tokens received
     */
    function _executeAddLiquidity(AddLiquidityExecParams memory p) internal returns (uint256 lpAmount) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        IRouter routerCached = $.router;

        (uint256 amountADesired, uint256 amountBDesired) = _performOptimalSwap(p.tokenA, p.tokenB, p.amount);

        IERC20(p.tokenA).forceApprove(address(routerCached), amountADesired);
        IERC20(p.tokenB).forceApprove(address(routerCached), amountBDesired);
        uint256 amountA;
        uint256 amountB;
        {
            uint256 liquidity;
            uint256 factor = BASIS_POINTS - p.slippage;

            (amountA, amountB, liquidity) = routerCached.addLiquidity(
                IRouter.AddLiquidityParams({
                    tokenA: p.tokenA,
                    tokenB: p.tokenB,
                    amountADesired: amountADesired,
                    amountBDesired: amountBDesired,
                    amountAMin: (amountADesired * factor) / BASIS_POINTS,
                    amountBMin: (amountBDesired * factor) / BASIS_POINTS,
                    to: address($.vault),
                    deadline: p.deadline
                })
            );
            lpAmount = liquidity;
        }

        {
            uint256 dustA = amountADesired - amountA;
            uint256 dustB = amountBDesired - amountB;
            if (dustA != 0 || dustB != 0) {
                _transferDust(p.tokenA, dustA, p.dustRecipient, address(routerCached));
                _transferDust(p.tokenB, dustB, p.dustRecipient, address(routerCached));
            }
        }
    }

    /**
     * @notice Executes the liquidity removal
     * @param p The parameters for executing the liquidity removal
     */
    function _executeRemoveLiquidity(RemoveLiquidityExecParams memory p) internal {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        address pairAddress = _getPairAddress(p.tokenA, p.tokenB);

        $.vault.release(pairAddress, address(this), p.lpAmount);

        IPair(pairAddress).approve(address($.router), p.lpAmount);

        (uint256 amountAMin, uint256 amountBMin) = _calculateRemovalMins(p.tokenA, p.tokenB, p.lpAmount, p.slippage);
        $.router.removeLiquidity(
            IRouter.RemoveLiquidityParams({
                tokenA: p.tokenA,
                tokenB: p.tokenB,
                liquidity: p.lpAmount,
                amountAMin: amountAMin,
                amountBMin: amountBMin,
                to: p.recipient,
                deadline: p.deadline
            })
        );
    }

    /**
     * @notice Executes the token swap
     * @param p The parameters for executing the swap
     */
    function _executeSwap(SwapExecParams memory p) internal {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();

        IERC20 tokenIn = IERC20(p.tokenA);
        uint256 balanceBefore = tokenIn.balanceOf(address(this));

        $.vault.release(p.tokenA, address(this), p.amountA);
        tokenIn.forceApprove(address($.router), p.amountA);

        address[] memory path = new address[](2);
        path[0] = p.tokenA;
        path[1] = p.tokenB;

        $.router.swapTokensForExactTokens(
            IRouter.SwapTokensForExactTokensParams({
                amountOut: p.amountB,
                amountInMax: p.amountA,
                path: path,
                to: address($.vault),
                deadline: p.deadline
            })
        );

        uint256 balanceAfter = tokenIn.balanceOf(address(this));
        _transferDust(p.tokenA, balanceAfter - balanceBefore, p.dustRecipient, address($.router));
    }

    /**
     * @notice Performs optimal swap for liquidity addition
     * @param tokenA The first token being added
     * @param tokenB The second token being added
     * @param amount The total amount of the asset being added
     * @return remainingInputAmount The amount of the original asset remaining after the swap
     * @return pairTokenReceived The amount of the paired asset received from the swap
     */
    function _performOptimalSwap(
        address tokenA,
        address tokenB,
        uint256 amount
    ) internal returns (uint256 remainingInputAmount, uint256 pairTokenReceived) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();

        IPair pair = IPair(_getPairAddress(tokenA, tokenB));
        (uint256 reserve0, uint256 reserve1, ) = pair.getReserves();
        (uint256 reserveInput, ) = tokenA < tokenB ? (reserve0, reserve1) : (reserve1, reserve0);

        uint256 amountToSwap = _calculateOptimalSwapAmount(amount, reserveInput);
        require(amountToSwap != 0 && amountToSwap < amount, ZendexAmmManager__ZeroAmount());

        remainingInputAmount = amount - amountToSwap;

        IERC20(tokenA).forceApprove(address($.router), amountToSwap);

        address[] memory path = new address[](2);
        path[0] = tokenA;
        path[1] = tokenB;

        uint256[] memory amounts = $.router.swapExactTokensForTokens(
            IRouter.SwapExactTokensForTokensParams({
                amountIn: amountToSwap,
                amountOutMin: 0,
                path: path,
                to: address(this),
                deadline: block.timestamp + 300
            })
        );

        pairTokenReceived = amounts[1];
    }

    /**
     * @notice Transfers dust tokens to the recipient
     * @param token The token to transfer
     * @param dust The amount of dust to transfer
     * @param recipient The address to receive the dust
     * @param routerAddress The router address to reset approval for
     */
    function _transferDust(address token, uint256 dust, address recipient, address routerAddress) internal {
        if (dust == 0) return;

        IERC20(token).safeTransfer(recipient, dust);
        IERC20(token).forceApprove(routerAddress, 0);
    }

    /**
     * @notice Parses add liquidity operation inputs into structured data
     * @param publicInputs Public inputs from the ZK proof (Field elements):
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = slippage (Field)
     *        [3] = deadline (Field)
     *        [4] = nullifier (Field)
     *        [5] = liquidity_commitment (Field)
     *        [6] = tag (Field)
     *        [7] = dust_recipient (Field)
     * @return p The parsed add liquidity parameters.
     */
    function _parseAddLiquidityInputs(
        bytes32[] calldata publicInputs
    ) internal view returns (AddLiquidityParams memory p) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();

        p = AddLiquidityParams({
            tokenA: $.vault.assets(IVault.Asset(uint256(publicInputs[0]))),
            tokenB: $.vault.assets(
                IVault.Asset(
                    uint256(
                        uint256(publicInputs[0]) == uint256(IVault.Asset.ZEN) ? IVault.Asset.USDT : IVault.Asset.ZEN
                    )
                )
            ),
            amount: uint256(publicInputs[1]),
            slippage: uint256(publicInputs[2]),
            deadline: uint256(publicInputs[3]),
            nullifier: uint256(publicInputs[4]),
            liquidityCommitment: uint256(publicInputs[5]),
            tag: uint256(publicInputs[6]),
            dustRecipient: address(uint160(uint256(publicInputs[7])))
        });
    }

    /**
     * @notice Parses remove liquidity operation inputs into structured data
     * @param publicInputs Public inputs from the ZK proof (Field elements):
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = slippage (Field)
     *        [3] = deadline (Field)
     *        [4] = nullifier (Field)
     *        [5] = liquidity_commitment (Field)
     *        [6] = tag (Field)
     *        [7] = recipient (Field)
     * @return p The parsed remove liquidity parameters.
     */
    function _parseRemoveLiquidityInputs(
        bytes32[] calldata publicInputs
    ) internal view returns (RemoveLiquidityParams memory p) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();

        p = RemoveLiquidityParams({
            tokenA: $.vault.assets(IVault.Asset(uint256(publicInputs[0]))),
            tokenB: $.vault.assets(
                IVault.Asset(
                    uint256(publicInputs[0]) == uint256(IVault.Asset.ZEN) ? IVault.Asset.USDT : IVault.Asset.ZEN
                )
            ),
            amount: uint256(publicInputs[1]),
            slippage: uint256(publicInputs[2]),
            deadline: uint256(publicInputs[3]),
            liquidityNullifier: uint256(publicInputs[4]),
            liquidityCommitment: uint256(publicInputs[5]),
            tag: uint256(publicInputs[6]),
            recipient: address(uint160(uint256(publicInputs[7])))
        });
    }

    /**
     * @notice Parses swap inputs from public inputs array
     * @param publicInputs The public inputs array
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = output_asset_id (Field)
     *        [3] = output_amount (Field)
     *        [4] = deadline (Field)
     *        [5] = nullifier (Field)
     *        [6] = swap_commitment (Field)
     *        [7] = tag (Field)
     *        [8] = dust_recipient (Field)
     * @return p The parsed swap parameters
     */
    function _parseSwapInputs(bytes32[] calldata publicInputs) internal view returns (SwapParams memory p) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();

        p = SwapParams({
            tokenA: $.vault.assets(IVault.Asset(uint256(publicInputs[0]))),
            amountA: uint256(publicInputs[1]),
            tokenB: $.vault.assets(IVault.Asset(uint256(publicInputs[2]))),
            amountB: uint256(publicInputs[3]),
            deadline: uint256(publicInputs[4]),
            nullifier: uint256(publicInputs[5]),
            swapCommitment: uint256(publicInputs[6]),
            tag: uint256(publicInputs[7]),
            dustRecipient: address(uint160(uint256(publicInputs[8])))
        });
    }

    /**
     * @notice Calculates the minimum amounts for removing liquidity
     * @param tokenA First token
     * @param tokenB Second token
     * @param lpAmount The amount of LP tokens to remove
     * @param slippageBps The slippage in basis points
     * @return amountAMin The minimum amount of tokenA to receive
     * @return amountBMin The minimum amount of tokenB to receive
     */
    function _calculateRemovalMins(
        address tokenA,
        address tokenB,
        uint256 lpAmount,
        uint256 slippageBps
    ) internal view returns (uint256 amountAMin, uint256 amountBMin) {
        IPair pair = IPair(_getPairAddress(tokenA, tokenB));
        uint256 totalSupply = pair.totalSupply();

        uint256 balanceA = IERC20(tokenA).balanceOf(address(pair));
        uint256 balanceB = IERC20(tokenB).balanceOf(address(pair));

        uint256 amountAExpected = (lpAmount * balanceA) / totalSupply;
        uint256 amountBExpected = (lpAmount * balanceB) / totalSupply;

        uint256 factor = BASIS_POINTS - slippageBps;
        amountAMin = (amountAExpected * factor) / BASIS_POINTS;
        amountBMin = (amountBExpected * factor) / BASIS_POINTS;
    }

    /**
     * @notice Validates that one of the tokens is ZEN and they are not the same
     * @param tokenA First token
     * @param tokenB Second token
     */
    function _validateZenPair(address tokenA, address tokenB) internal view {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        require(
            tokenA == $.vault.assets(IVault.Asset.ZEN) || tokenB == $.vault.assets(IVault.Asset.ZEN),
            ZendexAmmManager__MustPairWithZen()
        );
        require(tokenA != tokenB, ZendexAmmManager__CannotPairAssetWithItself());
    }

    /**
     * @notice Retrieves the pair address for two assets
     * @param tokenA First token
     * @param tokenB Second token
     * @return pairAddress The address of the liquidity pair
     */
    function _getPairAddress(address tokenA, address tokenB) internal view returns (address pairAddress) {
        ZendexAmmManagerStorage storage $ = _ammManagerStorage();
        pairAddress = IFactory($.router.factory()).getPair(tokenA, tokenB);
        require(pairAddress != address(0), ZendexAmmManager__PairDoesNotExist());
    }

    /**
     * @notice Validates that the provided slippage is within acceptable limits
     * @param slippage The slippage in basis points to validate
     */
    function _validateSlippage(uint256 slippage) internal pure {
        // solhint-disable-next-line gas-strict-inequalities
        require(slippage <= MAX_SLIPPAGE_BASIS_POINTS, ZendexAmmManager__SlippageTooHigh());
    }

    /**
     * @notice Calculates the optimal swap amount for adding liquidity
     * @param inputAmount The total amount of the asset being added
     * @param reserveInput The reserve of the input asset in the pair
     * @return The optimal amount of the input asset to swap for the paired asset
     */
    function _calculateOptimalSwapAmount(uint256 inputAmount, uint256 reserveInput) internal pure returns (uint256) {
        if (reserveInput == 0) {
            return 0;
        }

        uint256 x = reserveInput;
        uint256 inner = x * (x * 399000625 + inputAmount * 399000000);
        return (Math.sqrt(inner) - x * 19975) / 19950;
    }

    /**
     * @notice Sorts two token addresses.
     * @param tokenA The first token address.
     * @param tokenB The second token address.
     * @return token0 The address of the first token (sorted).
     * @return token1 The address of the second token (sorted).
     */
    function _sortTokens(address tokenA, address tokenB) internal pure returns (address token0, address token1) {
        (token0, token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
    }

    /**
     * @notice Accessor for AMM manager storage
     * @return $ The AMM manager storage struct
     */
    // solhint-disable-next-line use-natspec
    function _ammManagerStorage() internal pure returns (ZendexAmmManagerStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _AMM_MANAGER_STORAGE_SLOT
        }
    }
}
