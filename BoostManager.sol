// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";

import {IBoostManager} from "./interfaces/IBoostManager.sol";
import {IZendexStaking} from "./interfaces/IZendexStaking.sol";

/**
 * @title BoostManager
 * @author lumos-codes-dev
 * @notice Calculates user boost percentages based on staked locks
 * @dev Implements boost formula using linear interpolation:
 * f(amount, duration) = BASE_BOOST + VARIABLE_BOOST * [(amountFactor + durationFactor) / 2]
 * where amountFactor = (amount - LOCK_MIN) / (LOCK_MAX - LOCK_MIN)
 * and durationFactor = (duration - 1) / (24 - 1)
 * Result: 5% base boost + 0-20% variable boost = 5-25% total boost range
 */
contract BoostManager is Initializable, UUPSUpgradeable, AccessControlUpgradeable, IBoostManager {
    /**
     * @notice Zendex Boost Manager Storage Layout
     * @dev This struct defines the storage layout for the boost manager contract.
     */
    struct ZendexBoostManagerStorage {
        /// @notice Staking contract reference
        IZendexStaking staking;
    }

    /// @notice Maximum boost percentage in basis points (25%)
    uint256 public constant MAX_BOOST_BPS = 2500;

    /// @notice Base boost percentage in basis points (5%)
    uint256 public constant BASE_BOOST_BPS = 500;

    /// @notice Minimum lock amount (scaled by 10^18 for precision)
    uint256 public constant LOCK_MIN = 1000 * 1e18;

    /// @notice Maximum lock amount for full saturation (scaled by 10^18)
    uint256 public constant LOCK_MAX = 500000 * 1e18;

    /// @notice Minimum lock duration in months (1 month)
    uint256 public constant LOCK_DURATION_MIN = 1;

    /// @notice Maximum lock duration in months (24 months)
    uint256 public constant LOCK_DURATION_MAX = 24;

    /// @dev Storage slot for boost manager contract
    // keccak256(abi.encode(uint256(keccak256("zendex.boost.manager.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _BOOST_MANAGER_STORAGE_SLOT =
        0x9b637f32b5b6c79a03c2c58a4c7bd5d2ce384924f9f0aa99be253fb1343bd300;

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Initializes the BoostManager contract
     * @param admin The admin address
     * @param staking The STAKING contract address
     */
    function initialize(address admin, address staking) external initializer {
        require(admin != address(0) && staking != address(0), BoostManager__ZeroAddress());

        __UUPSUpgradeable_init();
        __AccessControl_init();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);

        ZendexBoostManagerStorage storage $ = _boostManagerStorage();
        $.staking = IZendexStaking(staking);
    }

    /**
     * @notice Get the active boost for a user
     * @param user The user address
     * @return boostBps The boost percentage in basis points
     */
    function getUserBoost(address user) external view returns (uint256) {
        ZendexBoostManagerStorage storage $ = _boostManagerStorage();
        IZendexStaking.Stake memory stake = $.staking.getUserStake(user);

        if (stake.amount == 0 || block.timestamp > stake.unlockTime) {
            return 0;
        }

        return _getBoost(stake.amount, stake.periodsCount);
    }

    /**
     * @notice Calculate boost percentage based on amount and duration
     * @dev Uses linear interpolation:
     * - Amount factor: 0-100% from LOCK_MIN to LOCK_MAX
     * - Duration factor: 0-100% from 1 to 24 months
     * - Boost = 500 bps (5%) + average(amountFactor, durationFactor) * 2000 bps (20%)
     * @param amount The lock amount
     * @param durationMonths The lock duration in months
     * @return boostBps The boost percentage in basis points (500-2500)
     */
    function getBoost(uint256 amount, uint256 durationMonths) external pure returns (uint256 boostBps) {
        return _getBoost(amount, durationMonths);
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
     * @notice Calculate boost percentage based on amount and duration
     * @dev Uses linear interpolation to provide smooth boost progression:
     * - Returns 0 if no stake (amount == 0)
     * - Calculates amountFactor: (amount - LOCK_MIN) / (LOCK_MAX - LOCK_MIN)
     * - Calculates durationFactor: (duration - 1) / 23
     * - Returns BASE_BOOST_BPS + (average of factors) * 2000 bps
     * - Scaled by 1e6 to prevent overflow in calculations
     * @param amount The lock amount
     * @param durationMonths The lock duration in months
     * @return boostBps The boost percentage in basis points (0 or 500-2500)
     */
    function _getBoost(uint256 amount, uint256 durationMonths) internal pure returns (uint256 boostBps) {
        // Return 0 boost if no stake exists
        if (amount == 0) {
            return 0;
        }

        uint256 amountFactor;
        if (amount > LOCK_MIN) {
            uint256 amountDiff = amount - LOCK_MIN;
            uint256 maxRange = LOCK_MAX - LOCK_MIN;
            // solhint-disable-next-line gas-strict-inequalities
            if (amountDiff >= maxRange) {
                amountFactor = 1e18;
            } else {
                uint256 amountScaled = amountDiff / 1e6;
                uint256 maxScaled = maxRange / 1e6;
                amountFactor = (amountScaled * 1e18) / maxScaled;
                if (amountFactor > 1e18) amountFactor = 1e18;
            }
        }

        uint256 durationFactor;
        if (durationMonths > LOCK_DURATION_MIN) {
            uint256 durationDiff = durationMonths - LOCK_DURATION_MIN;
            uint256 maxDuration = LOCK_DURATION_MAX - LOCK_DURATION_MIN;
            // solhint-disable-next-line gas-strict-inequalities
            if (durationDiff >= maxDuration) {
                durationFactor = 1e18;
            } else {
                durationFactor = (durationDiff * 1e18) / maxDuration;
                if (durationFactor > 1e18) durationFactor = 1e18;
            }
        }

        uint256 avgFactor = (amountFactor + durationFactor) / 2;
        uint256 variableBoost = (avgFactor * 2000) / 1e18;

        boostBps = BASE_BOOST_BPS + variableBoost;

        if (boostBps > MAX_BOOST_BPS) {
            boostBps = MAX_BOOST_BPS;
        }
    }

    /**
     * @notice Accessor for boost manager storage
     * @return $ The boost manager storage struct
     */
    // solhint-disable-next-line use-natspec
    function _boostManagerStorage() internal pure returns (ZendexBoostManagerStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _BOOST_MANAGER_STORAGE_SLOT
        }
    }
}
