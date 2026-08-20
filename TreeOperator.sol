// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

import {PoseidonT3} from "poseidon-solidity/PoseidonT3.sol";

import {ITreeOperator} from "./interfaces/ITreeOperator.sol";

/**
 * @title TreeOperator
 * @author lumos-codes-dev
 * @notice Implementation of a Merkle tree operator for zero-knowledge proofs system.
 */
contract TreeOperator is AccessControl, ITreeOperator {
    /// @notice Role identifier for the vault manager role
    bytes32 public constant VAULT_MANAGER_ROLE = keccak256("VAULT_MANAGER_ROLE");

    /// @notice Role identifier for the amm manager role
    bytes32 public constant AMM_MANAGER_ROLE = keccak256("AMM_MANAGER_ROLE");

    /// @notice Role identifier for the order book manager role
    bytes32 public constant ORDER_BOOK_MANAGER_ROLE = keccak256("ORDER_BOOK_MANAGER_ROLE");

    /// @notice The depth of the Merkle tree
    uint8 public immutable DEPTH;
    /// @notice The maximum number of leaves in the tree
    uint256 public immutable MAX_LEAVES;

    /// @notice The current root of the Merkle tree
    uint256 public currentRoot;
    /// @notice Current number of leaves in the tree
    uint256 public leafCount;
    /// @notice Current epoch number
    uint256 public currentEpoch;

    /// @notice Stored commitments tracking to prevent accidentional deposits with the same commitment
    mapping(uint256 commitment => bool exists) public commitments;
    /// @notice Nullifier usage tracking
    mapping(uint256 nullifier => bool used) public nullifierUsed;
    /// @notice Liquidity positions tracking
    mapping(uint256 liquidityCommitment => uint256 lpAmount) public liquidityPositions;

    /// @notice Cancellation deadlines for orders that have been requested to cancel
    /// @dev This is used to inform whether the order book operator canceled an order before deadline or after it
    /// For now, this is view-only and not enforced by the contract, but can be used in the future for punishment
    /// or other mechanisms
    mapping(uint256 spotCommitment => uint256 cancellationDeadline) public cancellationDeadlines;

    /// @notice Mapping from level to the current filled hashes at that level
    /// @dev Level 0 is the leaf level, level DEPTH is the root
    mapping(uint256 level => uint256[] hashes) internal _levelHashes;
    /// @notice Zero hashes for empty subtrees at each level
    mapping(uint256 level => uint256 zeroHash) internal _zeroHashes;
    /// @notice Mapping from leaf value to its index in the tree
    mapping(uint256 leaf => uint256 index) internal _leafToIndex;
    /// @notice Historical roots by epoch - stores root hash for each epoch (each insert)
    mapping(uint256 epoch => uint256 root) internal _historicalRoots;
    /// @notice Level hashes by epoch - stores complete tree structure for historical proofs
    mapping(uint256 epoch => mapping(uint256 level => uint256[] hashes)) internal _epochLevelHashes;
    /// @notice Order book mapping from spot commitment to order metadata for tracking order lifecycle
    /// and preventing reuse of spot commitments
    mapping(uint256 spotCommitment => OrderMetadata order) internal _orderBook;

    /**
     * @notice Modifier to restrict access to manager roles (vault, amm, orderBook)
     */
    modifier onlyManager() {
        require(
            hasRole(VAULT_MANAGER_ROLE, _msgSender()) ||
                hasRole(AMM_MANAGER_ROLE, _msgSender()) ||
                hasRole(ORDER_BOOK_MANAGER_ROLE, _msgSender()),
            TreeOperator__Unauthorized()
        );
        _;
    }

    /**
     * @notice Initializes the Merkle tree contract
     * @param p Parameters for initializing the MerkleTree contract
     */
    constructor(InitializeParams memory p) {
        require(p.depth != 0 && p.depth < 33, TreeOperator__InvalidTreeDepth());

        _grantRole(DEFAULT_ADMIN_ROLE, p.admin);

        _grantRole(VAULT_MANAGER_ROLE, p.vaultManager);
        _grantRole(AMM_MANAGER_ROLE, p.ammManager);
        _grantRole(ORDER_BOOK_MANAGER_ROLE, p.orderBookManager);

        DEPTH = p.depth;
        MAX_LEAVES = 2 ** p.depth;

        _initializeZeroHashes();
        currentRoot = _zeroHashes[p.depth];
    }

    /**
     * @notice Adds a leaf to the Merkle tree and updates the root
     * @param leaf The leaf value to add
     * @return epoch The epoch number after insertion
     */
    function insert(uint256 leaf) external onlyManager returns (uint256 epoch) {
        require(leafCount < MAX_LEAVES, TreeOperator__TreeFull());
        require(!commitments[leaf], TreeOperator__CommitmentAlreadyAdded());

        commitments[leaf] = true;
        _leafToIndex[leaf] = leafCount;

        _levelHashes[0].push(leaf);

        uint256 currentHash = leaf;
        uint256 currentIndex = leafCount;

        for (uint256 level; level < DEPTH; ++level) {
            if (currentIndex % 2 == 0) {
                uint256 rightSibling = _levelHashes[level].length > currentIndex + 1
                    ? _levelHashes[level][currentIndex + 1]
                    : _zeroHashes[level];
                currentHash = _hashPair(currentHash, rightSibling);
            } else {
                currentHash = _hashPair(_levelHashes[level][currentIndex - 1], currentHash);
            }

            currentIndex = currentIndex / 2;
            // solhint-disable-next-line gas-strict-inequalities
            if (_levelHashes[level + 1].length <= currentIndex) {
                _levelHashes[level + 1].push(currentHash);
            } else {
                _levelHashes[level + 1][currentIndex] = currentHash;
            }
        }

        currentRoot = currentHash;

        _historicalRoots[currentEpoch] = currentRoot;

        // solhint-disable-next-line gas-strict-inequalities
        for (uint256 level = 0; level <= DEPTH; ++level) {
            uint256 length = _levelHashes[level].length;
            for (uint256 i = 0; i < length; ++i) {
                _epochLevelHashes[currentEpoch][level].push(_levelHashes[level][i]);
            }
        }

        epoch = currentEpoch;
        emit LeafInserted(currentEpoch, leafCount, leaf, currentRoot);
        ++leafCount;
        ++currentEpoch;
    }

    /**
     * @notice Marks a nullifier as used
     * @param nullifier The nullifier to mark as used
     */
    function consume(uint256 nullifier) external onlyManager {
        nullifierUsed[nullifier] = true;
    }

    /**
     * @notice Tracks a liquidity position
     * @param liquidityCommitment The liquidity commitment
     * @param lpAmount The amount of LP tokens
     */
    function trackPosition(uint256 liquidityCommitment, uint256 lpAmount) external onlyRole(AMM_MANAGER_ROLE) {
        liquidityPositions[liquidityCommitment] = lpAmount;
    }

    /**
     * @notice Removes a tracked liquidity position
     * @param liquidityCommitment The liquidity commitment to remove
     */
    function removePosition(uint256 liquidityCommitment) external onlyRole(AMM_MANAGER_ROLE) {
        delete liquidityPositions[liquidityCommitment];
    }

    /**
     * @notice Opens an order by committing a spot commitment to prevent reuse
     * @param p Parameters for opening an order
     */
    function openOrder(OpenOrderParams calldata p) external onlyRole(ORDER_BOOK_MANAGER_ROLE) {
        _orderBook[p.spotCommitment] = OrderMetadata({
            tokenIn: p.tokenIn,
            tokenOut: p.tokenOut,
            amountIn: p.amountIn,
            amountOut: p.amountOut,
            executeCommitment: p.executeCommitment,
            cancelCommitment: p.cancelCommitment,
            status: OrderStatus.OPEN
        });
    }

    /**
     * @notice Sets the status of a limit order
     * @param spotCommitment The spot commitment of the order
     * @param status The new status to set
     */
    function updateOrderStatus(uint256 spotCommitment, OrderStatus status) external onlyRole(ORDER_BOOK_MANAGER_ROLE) {
        OrderStatus currentStatus = _orderBook[spotCommitment].status;
        require(
            currentStatus == OrderStatus.OPEN || currentStatus == OrderStatus.CANCEL_REQUESTED,
            TreeOperator__OrderNotFoundOrClosed()
        );
        _orderBook[spotCommitment].status = status;
    }

    /**
     * @notice Sets the cancellation deadline for an order that has been requested to cancel
     * @param spotCommitment The spot commitment of the order
     * @param deadline The cancellation deadline as a block number
     */
    function setCancellationDeadline(
        uint256 spotCommitment,
        uint256 deadline
    ) external onlyRole(ORDER_BOOK_MANAGER_ROLE) {
        cancellationDeadlines[spotCommitment] = deadline;
    }

    /**
     * @notice Checks if order with the given spot commitment exists
     * @param spotCommitment The spot commitment to check
     * @return True if the order exists, false otherwise
     */
    function orderExists(uint256 spotCommitment) external view returns (bool) {
        return _orderBook[spotCommitment].status != OrderStatus.NONE;
    }

    /**
     * @notice Gets the order metadata for a specific spot commitment
     * @param spotCommitment The spot commitment to get the order metadata for
     * @return The order metadata associated with the spot commitment
     */
    function getOrder(uint256 spotCommitment) external view returns (OrderMetadata memory) {
        return _orderBook[spotCommitment];
    }

    /**
     * @notice Gets the current Merkle tree data
     * @return The Merkle tree data including depth, current root, and current number of leaves
     */
    function getTree() external view returns (TreeMetadata memory) {
        return TreeMetadata({depth: DEPTH, root: currentRoot, leafCount: leafCount, epochId: currentEpoch});
    }

    /**
     * @notice Gets the Merkle proof for a specific leaf value
     * @param leaf The leaf value to get the proof for
     * @return proof The Merkle proof as an array of sibling hashes and their indices
     */
    function getProof(uint256 leaf) external view returns (Proof memory proof) {
        uint256 leafIndex = _leafToIndex[leaf];
        require(
            leafIndex != 0 || (leafCount != 0 && _levelHashes[0].length != 0 && _levelHashes[0][0] == leaf),
            TreeOperator__LeafNotFound()
        );

        return _generateProof(leafIndex, _levelHashes);
    }

    /**
     * @notice Gets the Merkle tree data for a specific epoch
     * @param epoch The epoch to get the tree data for
     * @return The Merkle tree data for the specified epoch
     */
    function getHistoricalTree(uint256 epoch) external view returns (TreeMetadata memory) {
        require(epoch < currentEpoch, TreeOperator__InvalidEpoch());
        return
            TreeMetadata({
                depth: DEPTH,
                root: _historicalRoots[epoch],
                leafCount: _epochLevelHashes[epoch][0].length,
                epochId: epoch
            });
    }

    /**
     * @notice Gets the historical root for a specific epoch
     * @param epochId The epoch ID to get the root for
     * @return root The root hash at the specified epoch
     */
    function getHistoricalRoot(uint256 epochId) external view returns (uint256 root) {
        require(epochId < currentEpoch, TreeOperator__InvalidEpoch());
        return _historicalRoots[epochId];
    }

    /**
     * @notice Gets the Merkle proof for a specific leaf value from a historical epoch
     * @param leaf The leaf value to get the proof for
     * @param epoch The epoch to get the proof from
     * @return proof The Merkle proof as an array of sibling hashes and their indices
     */
    function getHistoricalProof(uint256 leaf, uint256 epoch) external view returns (Proof memory proof) {
        require(epoch < currentEpoch, TreeOperator__InvalidEpoch());

        uint256 historicalLeafCount = _epochLevelHashes[epoch][0].length;
        uint256 leafIndex = type(uint256).max;

        for (uint256 i; i < historicalLeafCount; ++i) {
            if (_epochLevelHashes[epoch][0][i] == leaf) {
                leafIndex = i;
                break;
            }
        }

        require(leafIndex != type(uint256).max, TreeOperator__LeafNotFound());

        return _generateProof(leafIndex, _epochLevelHashes[epoch]);
    }

    /**
     * @notice Verifies a Merkle proof against a historical epoch root
     * @param leaf The leaf value to verify
     * @param proof The Merkle proof
     * @param epoch The epoch to verify against
     * @return True if the proof is valid for the specified epoch
     * @dev Historical proofs must be generated off-chain by replaying LeafInserted events
     */
    function verifyHistoricalProof(uint256 leaf, Proof calldata proof, uint256 epoch) external view returns (bool) {
        require(epoch < currentEpoch, TreeOperator__InvalidEpoch());
        require(
            proof.siblings.length == DEPTH && proof.siblings.length == proof.indices.length,
            TreeOperator__InvalidProofLength()
        );

        uint256 computedRoot = leaf;

        for (uint256 i; i < proof.siblings.length; ++i) {
            if (proof.indices[i] == 0) {
                // Current node is left, sibling is right
                computedRoot = _hashPair(computedRoot, proof.siblings[i]);
            } else {
                // Current node is right, sibling is left
                computedRoot = _hashPair(proof.siblings[i], computedRoot);
            }
        }

        return computedRoot == _historicalRoots[epoch];
    }

    /**
     * @notice Initialize zero hashes for empty subtrees
     * @dev Each level's zero hash is the hash of two zero hashes from the level below
     */
    function _initializeZeroHashes() private {
        // Level 0 zero hash is 0
        for (uint256 i; i < DEPTH; ++i) {
            _zeroHashes[i + 1] = _hashPair(_zeroHashes[i], _zeroHashes[i]);
        }
    }

    /**
     * @notice Generates a Merkle proof for a leaf at given index
     * @param leafIndex The index of the leaf
     * @param levelHashes The level hashes to use (current tree state)
     * @return proof The Merkle proof
     */
    function _generateProof(
        uint256 leafIndex,
        mapping(uint256 level => uint256[] hashes) storage levelHashes
    ) private view returns (Proof memory proof) {
        proof.siblings = new uint256[](DEPTH);
        proof.indices = new uint8[](DEPTH);

        uint256 currentIndex = leafIndex;
        uint256 proofLength;

        for (uint256 level; level < DEPTH; ++level) {
            bool isLeft = currentIndex % 2 == 0;
            uint256 siblingIndex;
            uint256 siblingHash;

            if (isLeft) {
                siblingIndex = currentIndex + 1;
                delete proof.indices[proofLength];
            } else {
                siblingIndex = currentIndex - 1;
                proof.indices[proofLength] = 1;
            }

            siblingHash = levelHashes[level].length > siblingIndex
                ? levelHashes[level][siblingIndex]
                : _zeroHashes[level];

            proof.siblings[proofLength] = siblingHash;
            ++proofLength;
            currentIndex = currentIndex / 2;
        }

        uint256[] memory resizedProof = new uint256[](proofLength);
        uint8[] memory resizedIndices = new uint8[](proofLength);

        for (uint256 i; i < proofLength; ++i) {
            resizedProof[i] = proof.siblings[i];
            resizedIndices[i] = proof.indices[i];
        }

        proof.siblings = resizedProof;
        proof.indices = resizedIndices;
    }

    /**
     * @notice Hash two uint256 values together using Poseidon
     * @param left The left input
     * @param right The right input
     * @return The resulting hash
     */
    function _hashPair(uint256 left, uint256 right) private pure returns (uint256) {
        return PoseidonT3.hash([left, right]);
    }
}
