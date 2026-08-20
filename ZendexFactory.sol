// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {IZendexFactory} from "./interfaces/IZendexFactory.sol";
import {ZendexPair} from "./ZendexPair.sol";

/**
 * @title ZendexFactory
 * @author lumos-codes-dev
 * @notice Factory contract for creating and managing Zendex token pairs
 */
contract ZendexFactory is Initializable, UUPSUpgradeable, AccessControlUpgradeable, IZendexFactory {
    /**
     * @notice Zendex Factory Storage Layout
     * @dev This struct defines the storage layout for the factory contract.
     */
    struct ZendexFactoryStorage {
        /// @notice Address that can change the feeTo address
        address feeToSetter;
        /// @notice Address to which fees are sent
        address feeTo;
        /// @notice Mapping from token addresses to pair addresses
        mapping(address => mapping(address => address)) pairs;
        /// @notice Array of all pair addresses
        address[] allPairs;
    }

    /// @dev Storage slot for factory contract
    // keccak256(abi.encode(uint256(keccak256("zendex.factory.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _FACTORY_STORAGE_SLOT =
        0x191a064418700c9d0cc5c35b4b1d0267dfeec010eedf08a9470899224ef55200;

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Initializes the ZendexFactory contract
     * @param admin Address with admin role
     * @param _feeToSetter Address that can change the feeTo address
     */
    function initialize(address admin, address _feeToSetter) external initializer {
        require(admin != address(0) && _feeToSetter != address(0), ZendexFactory__ZeroAddress());

        __UUPSUpgradeable_init();
        __AccessControl_init();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);

        ZendexFactoryStorage storage $ = _factoryStorage();
        $.feeToSetter = _feeToSetter;
    }

    /**
     * @notice Create a new pair for tokenA and tokenB
     * @param tokenA Address of tokenA
     * @param tokenB Address of tokenB
     * @return pair Address of the created pair
     */
    function createPair(address tokenA, address tokenB) external returns (address pair) {
        require(tokenA != tokenB, ZendexFactory__IdenticalAddresses());
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(token0 != address(0), ZendexFactory__ZeroAddress());

        ZendexFactoryStorage storage $ = _factoryStorage();
        require($.pairs[token0][token1] == address(0), ZendexFactory__PairExists());

        pair = address(new ZendexPair{salt: keccak256(abi.encodePacked(token0, token1))}());
        ZendexPair(pair).initialize(token0, token1);
        $.pairs[token0][token1] = pair;
        $.pairs[token1][token0] = pair; // populate mapping in the reverse direction
        $.allPairs.push(pair);
        emit PairCreated(token0, token1, pair, $.allPairs.length);
    }

    /**
     * @notice Set the address to which fees are sent
     * @param _feeTo Address to which fees are sent
     */
    function setFeeTo(address _feeTo) external {
        ZendexFactoryStorage storage $ = _factoryStorage();
        require(msg.sender == $.feeToSetter, ZendexFactory__Forbidden());
        $.feeTo = _feeTo;
    }

    /**
     * @notice Set the address that can change the feeTo address
     * @param _feeToSetter Address that can change the feeTo address
     */
    function setFeeToSetter(address _feeToSetter) external {
        require(_feeToSetter != address(0), ZendexFactory__ZeroAddress());

        ZendexFactoryStorage storage $ = _factoryStorage();
        require(msg.sender == $.feeToSetter, ZendexFactory__Forbidden());
        $.feeToSetter = _feeToSetter;
    }

    /**
     * @notice Get the number of pairs created
     * @return Length of the allPairs array
     */
    function allPairsLength() external view returns (uint256) {
        ZendexFactoryStorage storage $ = _factoryStorage();
        return $.allPairs.length;
    }

    /**
     * @notice Get the feeTo address
     * @return Address to which fees are sent
     */
    function feeTo() external view returns (address) {
        ZendexFactoryStorage storage $ = _factoryStorage();
        return $.feeTo;
    }

    /**
     * @notice Get the feeToSetter address
     * @return Address that can change the feeTo address
     */
    function feeToSetter() external view returns (address) {
        ZendexFactoryStorage storage $ = _factoryStorage();
        return $.feeToSetter;
    }

    /**
     * @notice Get the pair address for tokenA and tokenB
     * @param tokenA Address of tokenA
     * @param tokenB Address of tokenB
     * @return pair Address of the pair
     */
    function getPair(address tokenA, address tokenB) external view returns (address pair) {
        ZendexFactoryStorage storage $ = _factoryStorage();
        pair = $.pairs[tokenA][tokenB];
    }

    /**
     * @notice Get the pair address at a specific index
     * @param index Index of the pair in the allPairs array
     * @return Address of the pair
     */
    function allPairs(uint256 index) external view returns (address) {
        ZendexFactoryStorage storage $ = _factoryStorage();
        return $.allPairs[index];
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
     * @notice Accessor for staking storage
     * @return $ The staking storage struct
     */
    // solhint-disable-next-line use-natspec
    function _factoryStorage() internal pure returns (ZendexFactoryStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _FACTORY_STORAGE_SLOT
        }
    }
}
