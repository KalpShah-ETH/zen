// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IZendexStaking} from "./interfaces/IZendexStaking.sol";

/**
 * @title ZendexStaking
 * @author lumos-codes-dev
 * @notice Manages token locks for the Zendex protocol
 * @dev Handles token custody and lock/unlock mechanics
 */
contract ZendexStaking is
    Initializable,
    UUPSUpgradeable,
    AccessControlUpgradeable,
    ReentrancyGuardUpgradeable,
    IZendexStaking
{
    using SafeERC20 for IERC20;

    /**
     * @notice Zendex Staking Storage Layout
     * @dev This struct defines the storage layout for the staking contract.
     */
    struct ZendexStakingStorage {
        /// @notice Seconds in one lock period
        uint256 periodDuration;
        /// @notice Token used for locking
        IERC20 token;
        /// @notice User stakes mapping
        mapping(address user => Stake stakeData) userStakes;
    }

    /// @notice Minimum lock amount (scaled by 10^18 for precision)
    uint256 public constant LOCK_MIN = 1000 * 1e18;

    /// @notice Minimum lock duration in periods (PERIOD_DURATION)
    uint256 public constant LOCK_DURATION_MIN = 1;

    /// @notice Maximum lock duration in periods (PERIOD_DURATION)
    uint256 public constant LOCK_DURATION_MAX = 24;

    /// @dev Storage slot for staking contract
    // keccak256(abi.encode(uint256(keccak256("zendex.staking.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _STAKING_STORAGE_SLOT =
        0xebc9bb255725261313a762b04083a1d671f2a1b657d4bc59612fa6d23749b600;

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Initializes the ZendexStaking contract
     * @param admin The admin address with DEFAULT_ADMIN_ROLE
     * @param lockToken The token used for locking
     * @param periodDuration The duration of a period in seconds (1 month = 2,592,000 seconds)
     */
    function initialize(address admin, address lockToken, uint256 periodDuration) external initializer {
        require(admin != address(0) && lockToken != address(0), ZendexStaking__ZeroAddress());
        require(periodDuration != 0, ZendexStaking__ZeroAmount());

        __UUPSUpgradeable_init();
        __AccessControl_init();
        __ReentrancyGuard_init();

        _grantRole(DEFAULT_ADMIN_ROLE, admin);

        ZendexStakingStorage storage $ = _stakingStorage();
        $.token = IERC20(lockToken);
        $.periodDuration = periodDuration;
    }

    /**
     * @notice Create a new stake
     * @param amount The amount to lock (must be >= LOCK_MIN)
     * @param periodsCount The number of periods to lock the tokens (between LOCK_DURATION_MIN and LOCK_DURATION_MAX)
     */
    function stake(uint256 amount, uint256 periodsCount) external nonReentrant {
        // solhint-disable-next-line gas-strict-inequalities
        require(amount >= LOCK_MIN, ZendexStaking__AmountTooLow());
        require(
            // solhint-disable-next-line gas-strict-inequalities
            periodsCount >= LOCK_DURATION_MIN && periodsCount <= LOCK_DURATION_MAX,
            ZendexStaking__InvalidDuration()
        );

        ZendexStakingStorage storage $ = _stakingStorage();

        Stake storage userStake = $.userStakes[msg.sender];
        uint256 unlockTime = block.timestamp + (periodsCount * $.periodDuration);

        $.token.safeTransferFrom(msg.sender, address(this), amount);

        if (userStake.amount != 0) {
            // solhint-disable-next-line gas-strict-inequalities
            require(periodsCount >= userStake.periodsCount, ZendexStaking__DurationCannotBeDecreased());

            userStake.amount += amount;
            userStake.unlockTime = block.timestamp + (periodsCount * $.periodDuration);
            userStake.periodsCount = periodsCount;
            emit Staked(msg.sender, amount, periodsCount, userStake.unlockTime);
            return;
        }

        $.userStakes[msg.sender] = Stake({amount: amount, unlockTime: unlockTime, periodsCount: periodsCount});
        emit Staked(msg.sender, amount, periodsCount, unlockTime);
    }

    /**
     * @notice Unlock tokens after lock period expires
     */
    function unstake() external nonReentrant {
        ZendexStakingStorage storage $ = _stakingStorage();
        Stake memory userStake = $.userStakes[msg.sender];
        require(userStake.amount != 0, ZendexStaking__ZeroAmount());
        require(block.timestamp > userStake.unlockTime, ZendexStaking__StakeNotExpired());

        uint256 amount = userStake.amount;
        delete $.userStakes[msg.sender];

        $.token.safeTransfer(msg.sender, amount);

        emit Unstaked(msg.sender, amount);
    }

    /**
     * @notice Get a specific stake for a user
     * @param user The user address
     * @return stake The stake data
     */
    function getUserStake(address user) external view returns (Stake memory) {
        ZendexStakingStorage storage $ = _stakingStorage();
        return $.userStakes[user];
    }

    /**
     * @notice Get the staking token
     * @return The IERC20 staking token
     */
    function token() external view returns (IERC20) {
        ZendexStakingStorage storage $ = _stakingStorage();
        return $.token;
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
    function _stakingStorage() internal pure returns (ZendexStakingStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _STAKING_STORAGE_SLOT
        }
    }
}
