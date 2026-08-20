// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {BaseManager} from "./BaseManager.sol";

import {IZendexVault as IVault} from "./interfaces/IZendexVault.sol";
import {IZendexVerifierHub as IVerifierHub} from "./interfaces/IZendexVerifierHub.sol";
import {IZendexOrderBookManager} from "./interfaces/IZendexOrderBookManager.sol";
import {ITreeOperator} from "./interfaces/ITreeOperator.sol";

/**
 * @title Zendex Order Book Manager
 * @author lumos-codes-dev
 * @notice This contract manages limit order book with zero-knowledge proofs.
 */
contract ZendexOrderBookManager is Initializable, BaseManager, IZendexOrderBookManager {
    using SafeERC20 for IERC20;

    /**
     * @notice Zendex Order Book Manager Storage Layout
     * @dev This struct defines the storage layout for the order book manager contract.
     */
    struct ZendexOrderBookManagerStorage {
        /// @notice Zendex Vault contract
        IVault vault;
    }

    /// @notice Delay after which anyone can finalize cancellation
    uint256 public constant CANCEL_DELAY_BLOCKS = 1000;

    /// @notice Role identifier for the order book operator role
    bytes32 public constant ORDER_BOOK_OPERATOR_ROLE = keccak256("ORDER_BOOK_OPERATOR_ROLE");

    /// @dev Storage slot for order book manager contract
    // keccak256(abi.encode(uint256(keccak256("zendex.order.book.manager.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _ORDER_BOOK_MANAGER_STORAGE_SLOT =
        0xaf20bf414e1c86f5c2688de1b891d36fdbebe313ca8feeea2a0c2e183b80a400;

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
                p.verifierHub != address(0) &&
                p.vault != address(0) &&
                p.tree != address(0) &&
                p.orderBookOperator != address(0),
            BaseManager__ZeroAddress()
        );

        __BaseManager_init(p.admin, p.verifierHub, p.tree);

        ZendexOrderBookManagerStorage storage $ = _orderBookManagerStorage();
        $.vault = IVault(p.vault);

        _grantRole(ORDER_BOOK_OPERATOR_ROLE, p.orderBookOperator);
    }

    /**
     * @notice Creates a limit order by converting deposit to spot commitment with ZK proof
     * @param inclusion The inclusion proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     * @param order The limit order proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = asset_id_in (Field)
     *        [1] = asset_id_out (Field)
     *        [2] = amount_in (Field)
     *        [3] = amount_out (Field)
     *        [4] = nullifier (Field)
     *        [5] = spot_commitment (Field)
     *        [6] = execute_commitment (Field)
     *        [7] = cancel_commitment (Field)
     *        [8] = tag (Field)
     */
    function createOrder(ProofData calldata inclusion, ProofData calldata order) external {
        _verifyProof(inclusion, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(order, IVerifierHub.VerifierType.CREATE_ORDER);

        InclusionParams memory ip = _parseInclusionInputs(inclusion.publicInputs);
        CreateLimitOrderParams memory cp = _parseCreateOrderInputs(order.publicInputs);

        _validateTags(cp.tag, ip.tag);
        _validateNullifier(cp.nullifier);
        _validateTree(ip.depth, ip.root, ip.epochId);

        _validateOrder(cp.spotCommitment);

        _consume(cp.nullifier);

        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        $.tree.openOrder(
            ITreeOperator.OpenOrderParams({
                tokenIn: cp.tokenIn,
                tokenOut: cp.tokenOut,
                amountIn: cp.amountIn,
                amountOut: cp.amountOut,
                spotCommitment: cp.spotCommitment,
                executeCommitment: cp.executeCommitment,
                cancelCommitment: cp.cancelCommitment
            })
        );

        emit OrderCreated(cp.spotCommitment, cp.tokenIn, cp.tokenOut, cp.amountIn, cp.amountOut);
    }

    /**
     * @notice Executes limit orders by providing the spot commitments to execute.
     * @dev This function can only be called by the order book operator.
     * @param spotCommitments An array of spot commitments corresponding to the orders to execute
     * @dev The first spot commitment in the array is considered the taker order, and the rest are maker orders.
     */
    function executeOrders(uint256[] calldata spotCommitments) external onlyRole(ORDER_BOOK_OPERATOR_ROLE) {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        // At least 2 orders can be matched to fill both sides of the trade
        require(spotCommitments.length > 1, ZendexOrderBookManager__AtLeastTwoOrders());
        // First order is taker order
        ITreeOperator.OrderMetadata memory takerOrder = $.tree.getOrder(spotCommitments[0]);

        uint256 makerTotalAmountIn;
        uint256 makerTotalAmountOut;

        for (uint256 i; i < spotCommitments.length; ++i) {
            uint256 spotCommitment = spotCommitments[i];
            ITreeOperator.OrderMetadata memory order = $.tree.getOrder(spotCommitment);
            // Orders that are CANCEL_REQUESTED can still be executed
            require(
                order.status == ITreeOperator.OrderStatus.OPEN ||
                    order.status == ITreeOperator.OrderStatus.CANCEL_REQUESTED,
                ZendexOrderBookManager__OrderNotOpen()
            );

            if (i != 0) {
                // Token in taker order must match token out in maker order
                // Token out taker order must match token in maker order
                require(
                    takerOrder.tokenIn == order.tokenOut && takerOrder.tokenOut == order.tokenIn,
                    ZendexOrderBookManager__OrderTokenMismatch()
                );

                makerTotalAmountIn += order.amountIn;
                makerTotalAmountOut += order.amountOut;
            }

            _insert(order.executeCommitment);
            $.tree.updateOrderStatus(spotCommitment, ITreeOperator.OrderStatus.EXECUTED);
            // Now, it can be withdrawn via vault manager as deposit commitment
        }

        // Total amount in from maker orders must be equal to total amount out from taker order and
        // vice versa to ensure full fill of the taker order
        // For the first phase, it's All-or-Nothing
        require(
            makerTotalAmountIn == takerOrder.amountOut && makerTotalAmountOut == takerOrder.amountIn,
            ZendexOrderBookManager__InsufficientTotalMakerAmount()
        );

        emit OrdersExecuted(spotCommitments);
    }

    /**
     * @notice Requests cancellation of a limit order
     * @param cancelRequest The cancel request proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = spot_commitment (Field)
     */
    function requestCancelOrder(ProofData calldata cancelRequest) external {
        _verifyProof(cancelRequest, IVerifierHub.VerifierType.REQUEST_CANCEL_ORDER);

        ZendexBaseManagerStorage storage $ = _baseManagerStorage();

        uint256 spotCommitment = uint256(cancelRequest.publicInputs[0]);
        ITreeOperator.OrderMetadata memory order = $.tree.getOrder(spotCommitment);

        require(order.status == ITreeOperator.OrderStatus.OPEN, ZendexOrderBookManager__OrderNotOpen());

        uint256 cancellationDeadline = block.number + CANCEL_DELAY_BLOCKS;
        $.tree.setCancellationDeadline(spotCommitment, cancellationDeadline);
        $.tree.updateOrderStatus(spotCommitment, ITreeOperator.OrderStatus.CANCEL_REQUESTED);

        emit OrderCancelRequested(spotCommitment, cancellationDeadline);
    }

    /**
     * @notice Finalizes a cancel request and commits the refund commitment
     * @param spotCommitment Commitment of the spot order
     */
    function cancelLimitOrder(uint256 spotCommitment) external onlyRole(ORDER_BOOK_OPERATOR_ROLE) {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        ITreeOperator.OrderMetadata memory order = $.tree.getOrder(spotCommitment);
        require(
            order.status == ITreeOperator.OrderStatus.CANCEL_REQUESTED,
            ZendexOrderBookManager__CancelNotRequested()
        );

        _insert(order.cancelCommitment);
        $.tree.updateOrderStatus(spotCommitment, ITreeOperator.OrderStatus.CANCELED);

        emit OrderCanceled(spotCommitment, block.number, $.tree.cancellationDeadlines(spotCommitment));
    }

    /**
     * @notice Gets the vault address
     * @return The vault contract address
     */
    function vault() external view returns (address) {
        ZendexOrderBookManagerStorage storage $ = _orderBookManagerStorage();
        return address($.vault);
    }

    /**
     * @notice Parses limit order inputs from public inputs array
     * @param publicInputs The public inputs array
     * @return p The parsed limit order parameters
     */
    function _parseCreateOrderInputs(
        bytes32[] calldata publicInputs
    ) internal view returns (CreateLimitOrderParams memory p) {
        ZendexOrderBookManagerStorage storage $ = _orderBookManagerStorage();

        p = CreateLimitOrderParams({
            tokenIn: $.vault.assets(IVault.Asset(uint256(publicInputs[0]))),
            tokenOut: $.vault.assets(IVault.Asset(uint256(publicInputs[1]))),
            amountIn: uint256(publicInputs[2]),
            amountOut: uint256(publicInputs[3]),
            nullifier: uint256(publicInputs[4]),
            spotCommitment: uint256(publicInputs[5]),
            executeCommitment: uint256(publicInputs[6]),
            cancelCommitment: uint256(publicInputs[7]),
            tag: uint256(publicInputs[8])
        });
    }

    /**
     * @notice Validates that a spot commitment does not already exist
     * @param spotCommitment The spot commitment to validate
     */
    function _validateOrder(uint256 spotCommitment) internal view {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        require(!$.tree.orderExists(spotCommitment), ZendexOrderBookManager__OrderAlreadyExists());
    }

    /**
     * @notice Accessor for order book manager storage
     * @return $ The order book manager storage struct
     */
    // solhint-disable-next-line use-natspec
    function _orderBookManagerStorage() internal pure returns (ZendexOrderBookManagerStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _ORDER_BOOK_MANAGER_STORAGE_SLOT
        }
    }
}
