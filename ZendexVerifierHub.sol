// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {IZendexVerifierHub} from "./interfaces/IZendexVerifierHub.sol";

/**
 * @title ZendexVerifierHub
 * @author lumos-codes-dev
 * @notice Contract to manage ZK verifiers.
 */
contract ZendexVerifierHub is Initializable, UUPSUpgradeable, AccessControlUpgradeable, IZendexVerifierHub {
    /**
     * @notice Zendex Verifier Hub Storage Layout
     * @dev This struct defines the storage layout for the verifier hub contract.
     */
    struct ZendexVerifierHubStorage {
        /// @notice Verifiers for circuit verification
        mapping(VerifierType verifierType => address verifier) verifiers;
    }

    /// @dev Storage slot for verifier hub contract
    // keccak256(abi.encode(uint256(keccak256("zendex.verifier.hub.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _VERIFIER_HUB_STORAGE_SLOT =
        0x69a87f1c51cb94c077634f9f23da6f3e5188c4517a8636e44b3ebb37dca98500;

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Initializes the Verifier Hub contract
     * @param p Parameters for initializing the Verifier Hub
     */
    function initialize(InitializeParams calldata p) external initializer {
        __UUPSUpgradeable_init();
        __AccessControl_init();

        _grantRole(DEFAULT_ADMIN_ROLE, p.initialOwner);

        ZendexVerifierHubStorage storage $ = _verifierHubStorage();
        $.verifiers[VerifierType.DEPOSIT] = p.depositVerifier;
        $.verifiers[VerifierType.INCLUSION] = p.inclusionVerifier;
        $.verifiers[VerifierType.WITHDRAWAL] = p.withdrawalVerifier;
        $.verifiers[VerifierType.SPLIT] = p.splitVerifier;
        $.verifiers[VerifierType.JOIN] = p.joinVerifier;

        $.verifiers[VerifierType.ADD_LIQUIDITY] = p.addLiquidityVerifier;
        $.verifiers[VerifierType.REMOVE_LIQUIDITY] = p.removeLiquidityVerifier;
        $.verifiers[VerifierType.SWAP] = p.swapVerifier;

        $.verifiers[VerifierType.CREATE_ORDER] = p.createOrderVerifier;
        $.verifiers[VerifierType.REQUEST_CANCEL_ORDER] = p.requestCancelOrderVerifier;
    }

    /**
     * @notice Update the verifier address for a specific verifier type
     * @param verifierType The type of verifier to update
     * @param verifierAddress The new address of the verifier contract
     */
    function update(VerifierType verifierType, address verifierAddress) external onlyRole(DEFAULT_ADMIN_ROLE) {
        ZendexVerifierHubStorage storage $ = _verifierHubStorage();
        $.verifiers[verifierType] = verifierAddress;
    }

    /**
     * @notice Get the verifier address for a specific verifier type
     * @param verifierType The type of verifier
     * @return The address of the verifier contract
     */
    function getVerifier(VerifierType verifierType) external view override returns (address) {
        ZendexVerifierHubStorage storage $ = _verifierHubStorage();
        return $.verifiers[verifierType];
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
     * @notice Accessor for verifier hub storage
     * @return $ The verifier hub storage
     */
    // solhint-disable-next-line use-natspec
    function _verifierHubStorage() internal pure returns (ZendexVerifierHubStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _VERIFIER_HUB_STORAGE_SLOT
        }
    }
}
