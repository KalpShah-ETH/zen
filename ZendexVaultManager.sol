// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {BaseManager} from "./BaseManager.sol";

import {IZendexVaultManager} from "./interfaces/IZendexVaultManager.sol";
import {IZendexVault as IVault} from "./interfaces/IZendexVault.sol";
import {IZendexVerifierHub as IVerifierHub} from "./interfaces/IZendexVerifierHub.sol";

/**
 * @title Zendex Manager
 * @author lumos-codes-dev
 * @notice This contract manages the deposit, withdrawal, and liquidity provision of assets with zero-knowledge proofs.
 */
contract ZendexVaultManager is Initializable, BaseManager, IZendexVaultManager {
    using SafeERC20 for IERC20;

    /**
     * @notice Zendex Vault Manager Storage Layout
     * @dev This struct defines the storage layout for the vault manager contract.
     */
    struct ZendexVaultManagerStorage {
        /// @notice Zendex Vault contract
        IVault vault;
    }

    /// @dev Storage slot for vault manager contract
    // keccak256(abi.encode(uint256(keccak256("zendex.vault.manager.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _VAULT_MANAGER_STORAGE_SLOT =
        0xa1983aa99fafe0638a3fc32d16923531181b6bf69724da07596a4e26750e5700;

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
            p.vault != address(0) && p.admin != address(0) && p.verifierHub != address(0) && p.tree != address(0),
            BaseManager__ZeroAddress()
        );

        __BaseManager_init(p.admin, p.verifierHub, p.tree);

        ZendexVaultManagerStorage storage $ = _vaultManagerStorage();
        $.vault = IVault(p.vault);
    }

    /**
     * @notice Deposits an asset with a zero-knowledge proof.
     * @param data The proof data containing the serialized zero-knowledge proof and public inputs:
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = commitment (Field)
     */
    function deposit(ProofData calldata data) external {
        _verifyProof(data, IVerifierHub.VerifierType.DEPOSIT);

        DepositParams memory p = _parseDepositInputs(data.publicInputs);
        _insert(p.commitment);

        ZendexVaultManagerStorage storage $ = _vaultManagerStorage();
        IERC20(p.asset).safeTransferFrom(msg.sender, address($.vault), p.amount);
    }

    /**
     * @notice Withdraws an asset with a zero-knowledge proof.
     * @param inclusion The inclusion proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = merkle_depth (Field)
     *        [2] = epoch_id (Field)
     *        [3] = tag (Field)
     * @param withdrawal The withdrawal proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = asset_id (Field)
     *        [1] = amount (Field)
     *        [2] = nullifier (Field)
     *        [3] = tag (Field)
     *        [4] = recipient (Field)
     */
    function withdraw(ProofData calldata inclusion, ProofData calldata withdrawal) external {
        _verifyProof(inclusion, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(withdrawal, IVerifierHub.VerifierType.WITHDRAWAL);

        InclusionParams memory ip = _parseInclusionInputs(inclusion.publicInputs);
        WithdrawalParams memory wp = _parseWithdrawalInputs(withdrawal.publicInputs);

        _validateTags(wp.tag, ip.tag);
        _validateNullifier(wp.nullifier);
        _validateTree(ip.depth, ip.root, ip.epochId);
        _validateRecipient(wp.recipient);

        _consume(wp.nullifier);

        ZendexVaultManagerStorage storage $ = _vaultManagerStorage();
        $.vault.release(wp.asset, wp.recipient, wp.amount);
    }

    /**
     * @notice Splits a deposit into two new deposits with a zero-knowledge proof.
     * @param inclusion The inclusion proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     * @param splitData The split proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = nullifierA (Field)
     *        [1] = commitmentB (Field)
     *        [2] = commitmentC (Field)
     *        [3] = tag (Field)
     */
    function split(ProofData calldata inclusion, ProofData calldata splitData) external {
        _verifyProof(inclusion, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(splitData, IVerifierHub.VerifierType.SPLIT);

        InclusionParams memory ip = _parseInclusionInputs(inclusion.publicInputs);
        SplitParams memory sp = _parseSplitInputs(splitData.publicInputs);

        _validateTags(sp.tag, ip.tag);
        _validateNullifier(sp.nullifierA);
        _validateTree(ip.depth, ip.root, ip.epochId);

        _consume(sp.nullifierA);
        _insert(sp.commitmentB);
        _insert(sp.commitmentC);
    }

    /**
     * @notice Joins two deposits into one new deposit with a zero-knowledge proof.
     * @dev Inclusion proofs for both original deposits are required.
     * @param inclusionA The inclusion proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     * @param inclusionB The inclusion proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = merkle_root (Field)
     *        [1] = epoch_id (Field)
     *        [2] = tag (Field)
     * @param joinData The join proof containing the serialized zero-knowledge proof and public inputs:
     *        [0] = nullifierA (Field)
     *        [1] = nullifierB (Field)
     *        [2] = commitmentC (Field)
     *        [3] = tagA (Field)
     *        [4] = tagB (Field)
     */
    function join(ProofData calldata inclusionA, ProofData calldata inclusionB, ProofData calldata joinData) external {
        _verifyProof(inclusionA, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(inclusionB, IVerifierHub.VerifierType.INCLUSION);
        _verifyProof(joinData, IVerifierHub.VerifierType.JOIN);

        InclusionParams memory ipA = _parseInclusionInputs(inclusionA.publicInputs);
        InclusionParams memory ipB = _parseInclusionInputs(inclusionB.publicInputs);
        JoinParams memory jp = _parseJoinInputs(joinData.publicInputs);

        _validateTags(jp.tagA, ipA.tag);
        _validateTags(jp.tagB, ipB.tag);

        _validateNullifier(jp.nullifierA);
        _validateNullifier(jp.nullifierB);

        _validateTree(ipA.depth, ipA.root, ipA.epochId);
        _validateTree(ipB.depth, ipB.root, ipB.epochId);

        _consume(jp.nullifierA);
        _consume(jp.nullifierB);
        _insert(jp.commitmentC);
    }

    /**
     * @notice Gets the vault address
     * @return The vault contract address
     */
    function vault() external view returns (address) {
        ZendexVaultManagerStorage storage $ = _vaultManagerStorage();
        return address($.vault);
    }

    /**
     * @notice Parses deposit inputs from public inputs array
     * @param publicInputs The public inputs array
     * @return p The parsed deposit parameters
     */
    function _parseDepositInputs(bytes32[] calldata publicInputs) internal view returns (DepositParams memory p) {
        ZendexVaultManagerStorage storage $ = _vaultManagerStorage();

        uint256 assetId = uint256(publicInputs[0]);
        uint256 amount = uint256(publicInputs[1]);
        uint256 commitment = uint256(publicInputs[2]);

        p = DepositParams({asset: $.vault.assets(IVault.Asset(assetId)), amount: amount, commitment: commitment});
    }

    /**
     * @notice Parses withdrawal inputs from public inputs array
     * @param publicInputs The public inputs array
     * @return p The parsed withdrawal parameters
     */
    function _parseWithdrawalInputs(bytes32[] calldata publicInputs) internal view returns (WithdrawalParams memory p) {
        ZendexVaultManagerStorage storage $ = _vaultManagerStorage();

        uint256 assetId = uint256(publicInputs[0]);
        uint256 amount = uint256(publicInputs[1]);
        uint256 nullifier = uint256(publicInputs[2]);
        uint256 tag = uint256(publicInputs[3]);
        address recipient = address(uint160(uint256(publicInputs[4])));

        p = WithdrawalParams({
            asset: $.vault.assets(IVault.Asset(assetId)),
            amount: amount,
            nullifier: nullifier,
            recipient: recipient,
            tag: tag
        });
    }

    /**
     * @notice Parses split inputs from public inputs array
     * @param publicInputs The public inputs array
     * @return p The parsed split parameters
     */
    function _parseSplitInputs(bytes32[] calldata publicInputs) internal pure returns (SplitParams memory p) {
        uint256 nullifierA = uint256(publicInputs[0]);
        uint256 commitmentB = uint256(publicInputs[1]);
        uint256 commitmentC = uint256(publicInputs[2]);
        uint256 tag = uint256(publicInputs[3]);

        p = SplitParams({nullifierA: nullifierA, commitmentB: commitmentB, commitmentC: commitmentC, tag: tag});
    }

    /**
     * @notice Parses join inputs from public inputs array
     * @param publicInputs The public inputs array
     * @return p The parsed join parameters
     */
    function _parseJoinInputs(bytes32[] calldata publicInputs) internal pure returns (JoinParams memory p) {
        uint256 nullifierA = uint256(publicInputs[0]);
        uint256 nullifierB = uint256(publicInputs[1]);
        uint256 commitmentC = uint256(publicInputs[2]);
        uint256 tagA = uint256(publicInputs[3]);
        uint256 tagB = uint256(publicInputs[4]);

        p = JoinParams({
            nullifierA: nullifierA,
            nullifierB: nullifierB,
            commitmentC: commitmentC,
            tagA: tagA,
            tagB: tagB
        });
    }

    /**
     * @notice Accessor for vault manager storage
     * @return $ The vault manager storage struct
     */
    // solhint-disable-next-line use-natspec
    function _vaultManagerStorage() internal pure returns (ZendexVaultManagerStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _VAULT_MANAGER_STORAGE_SLOT
        }
    }
}
