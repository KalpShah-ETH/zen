// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {IVerifier} from "./interfaces/IVerifier.sol";
import {IZendexVerifierHub as IVerifierHub} from "./interfaces/IZendexVerifierHub.sol";
import {ITreeOperator} from "./interfaces/ITreeOperator.sol";

/**
 * @title Zendex BaseManager
 * @author lumos-codes-dev
 * @notice This contract manages the deposit, withdrawal, and liquidity provision of assets with zero-knowledge proofs.
 */
abstract contract BaseManager is Initializable, UUPSUpgradeable, AccessControlUpgradeable {
    /**
     * @notice Zendex Base Manager Storage Layout
     * @dev This struct defines the storage layout for the base manager contract.
     */
    struct ZendexBaseManagerStorage {
        /// @notice Verifier Hub contract
        IVerifierHub verifierHub;
        /// @notice Merkle Tree contract
        ITreeOperator tree;
    }

    /**
     * @dev Struct to hold proof data
     * @param proof The zero-knowledge proof bytes
     * @param publicInputs The public inputs associated with the proof
     */
    struct ProofData {
        bytes proof;
        bytes32[] publicInputs;
    }

    /**
     * @notice Parameters for an inclusion proof
     * @param root Merkle root used in the inclusion proof
     * @param depth Depth of the Merkle tree used in the inclusion proof
     * @param epochId Epoch ID used in the inclusion proof
     * @param tag Public tag associated with the inclusion proof
     */
    struct InclusionParams {
        uint256 root;
        uint256 depth;
        uint256 epochId;
        uint256 tag;
    }

    /// @dev Storage slot for base manager contract
    // keccak256(abi.encode(uint256(keccak256("zendex.base.manager.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _BASE_MANAGER_STORAGE_SLOT =
        0x383f071cf9536759166cfab52c51208bc782a04e2d964956140807987b1ff100;

    /// @notice Custom errors
    error BaseManager__VerificationFailed();
    error BaseManager__ZeroAddress();
    error BaseManager__InvalidMerkleRoot();
    error BaseManager__InvalidMerkleDepth();
    error BaseManager__NullifierConsumed();
    error BaseManager__TagsMismatch();
    error BaseManager__InvalidRecipient();

    /**
     * @notice Initializes the ZendexManager contract
     * @param admin The admin address with DEFAULT_ADMIN_ROLE
     * @param verifierHub Address of the Verifier Hub contract
     * @param tree Address of the Merkle Tree contract
     */
    // solhint-disable-next-line func-name-mixedcase, use-natspec
    function __BaseManager_init(address admin, address verifierHub, address tree) internal onlyInitializing {
        require(admin != address(0) && verifierHub != address(0) && tree != address(0), BaseManager__ZeroAddress());

        __UUPSUpgradeable_init();
        __AccessControl_init();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);

        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        $.verifierHub = IVerifierHub(verifierHub);
        $.tree = ITreeOperator(tree);
    }

    /**
     * @notice Inserts a commitment into the Merkle tree
     * @param commitment The commitment to insert
     * @return epochId The epoch ID of insertion
     */
    function _insert(uint256 commitment) internal returns (uint256 epochId) {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        epochId = $.tree.insert(commitment);
    }

    /**
     * @notice Consumes a nullifier in the Merkle tree
     * @param nullifier The nullifier to consume
     */
    function _consume(uint256 nullifier) internal {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        $.tree.consume(nullifier);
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
     * @notice Ensures the provided proof is verified by the specified verifier type
     * @param data The proof data containing the serialized zero-knowledge proof and public inputs
     * @param verifierType The type of verifier to use for verification
     */
    function _verifyProof(ProofData memory data, IVerifierHub.VerifierType verifierType) internal view {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        require(
            IVerifier($.verifierHub.getVerifier(verifierType)).verify(data.proof, data.publicInputs),
            BaseManager__VerificationFailed()
        );
    }

    /**
     * @notice Validates that a nullifier has not been used
     * @param nullifier The nullifier to validate
     */
    function _validateNullifier(uint256 nullifier) internal view {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        require(!$.tree.nullifierUsed(nullifier), BaseManager__NullifierConsumed());
    }

    /**
     * @notice Ensures the provided root matches the historical Merkle tree root
     * @param depth The depth of the Merkle tree to validate
     * @param root The Merkle tree root to validate
     * @param epochId The epoch ID to get the historical root for validation
     */
    function _validateTree(uint256 depth, uint256 root, uint256 epochId) internal view {
        ZendexBaseManagerStorage storage $ = _baseManagerStorage();
        require(depth == $.tree.DEPTH(), BaseManager__InvalidMerkleDepth());
        require(root == $.tree.getHistoricalRoot(epochId), BaseManager__InvalidMerkleRoot());
    }

    /**
     * @notice Validates that the recipient address is not zero and not the contract itself
     * @param recipient Address of the recipient to validate
     */
    function _validateRecipient(address recipient) internal view {
        require(recipient != address(0) && recipient != address(this), BaseManager__InvalidRecipient());
    }

    /**
     * @notice Validates that the nullifier tag matches the inclusion tag
     * @param nullifierTag The nullifier tag to validate
     * @param inclusionTag The inclusion tag to validate against
     */
    function _validateTags(uint256 nullifierTag, uint256 inclusionTag) internal pure {
        require(nullifierTag == inclusionTag, BaseManager__TagsMismatch());
    }

    /**
     * @notice Parses inclusion inputs from public inputs array
     * @param publicInputs The public inputs array
     * @return p The parsed inclusion parameters
     */
    function _parseInclusionInputs(bytes32[] calldata publicInputs) internal pure returns (InclusionParams memory p) {
        uint256 root = uint256(publicInputs[0]);
        uint256 depth = uint256(publicInputs[1]);
        uint256 epochId = uint256(publicInputs[2]);
        uint256 tag = uint256(publicInputs[3]);

        p = InclusionParams({root: root, depth: depth, epochId: epochId, tag: tag});
    }

    /**
     * @notice Accessor for base manager storage
     * @return $ The base manager storage struct
     */
    // solhint-disable-next-line use-natspec
    function _baseManagerStorage() internal pure returns (ZendexBaseManagerStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _BASE_MANAGER_STORAGE_SLOT
        }
    }
}
