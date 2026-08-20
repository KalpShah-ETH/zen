// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts-upgradeable/proxy/utils/UUPSUpgradeable.sol";
import {AccessControlUpgradeable} from "@openzeppelin/contracts-upgradeable/access/AccessControlUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IRewardsEngine} from "./interfaces/IRewardsEngine.sol";
import {IZendexRouter as IRouter} from "./interfaces/IZendexRouter.sol";
import {IWZEN} from "./interfaces/IWZEN.sol";
import {IBoostManager} from "./interfaces/IBoostManager.sol";

/**
 * @title RewardsEngine
 * @author lumos-codes-dev
 * @notice Manages treasury fees, user cashbacks, and burn operations with native coin conversion
 * @dev All withdrawals are automatically swapped to native coins through the router
 */
contract RewardsEngine is
    Initializable,
    UUPSUpgradeable,
    AccessControlUpgradeable,
    ReentrancyGuardUpgradeable,
    IRewardsEngine
{
    using SafeERC20 for IERC20;

    /**
     * @notice Zendex Rewards Engine Storage Layout
     * @dev This struct defines the storage layout for the rewards engine contract.
     */
    struct ZendexRewardsEngineStorage {
        /// @notice WZEN contract address
        address wzen;
        /// @notice The router contract used for swapping tokens to native
        IRouter router;
        /// @notice The boost manager contract for calculating user boosts
        IBoostManager boostManager;
        /// @notice Treasury balance per token
        mapping(address token => uint256 amount) treasuryBalances;
        /// @notice User cashback balances per token
        mapping(address user => mapping(address token => uint256 amount)) cashbackBalances;
        /// @notice User burn balances per token
        mapping(address user => mapping(address token => uint256 amount)) burnBalances;
        /// @notice Array of tokens a user has balances in
        mapping(address user => address[] tokens) userTokens;
        /// @notice Mapping to check if a token is already tracked for a user
        mapping(address user => mapping(address token => bool whetherTracked)) userHasToken;
    }

    /// @notice The role identifier for the router role
    bytes32 public constant ROUTER_ROLE = keccak256("ROUTER_ROLE");

    /// @notice Basis points denominator
    uint256 public constant BASIS_POINTS = 10000;

    /// @dev Storage slot for rewards engine contract
    // keccak256(abi.encode(uint256(keccak256("zendex.rewards.engine.storage.main")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 internal constant _REWARDS_ENGINE_STORAGE_SLOT =
        0xc45d72c3cb924838c7659e2c9267d2bea7bc06c1794650d396055c1bfea35900;

    /**
     * @notice Constructor to disable initializers
     * @custom:oz-upgrades-unsafe-allow constructor
     */
    constructor() {
        _disableInitializers();
    }

    /**
     * @notice Receive function to accept native coins from WZEN unwrapping
     */
    receive() external payable // solhint-disable-line no-complex-fallback
    {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        require(msg.sender == $.wzen, RewardsEngine__NonWZEN());
    }

    /**
     * @notice Initializes the RewardsEngine contract
     * @param p Parameters for initializing the RewardsEngine
     */
    function initialize(InitializeParams calldata p) external initializer {
        require(
            p.admin != address(0) && p.wzen != address(0) && p.boostManager != address(0) && p.router != address(0),
            RewardsEngine__ZeroAddress()
        );

        __UUPSUpgradeable_init();
        __AccessControl_init();
        __ReentrancyGuard_init();

        _grantRole(DEFAULT_ADMIN_ROLE, p.admin);
        _grantRole(ROUTER_ROLE, p.router);

        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        $.router = IRouter(p.router);
        $.wzen = p.wzen;
        $.boostManager = IBoostManager(p.boostManager);
    }

    /**
     * @notice Deposit all fees (treasury, cashback, and burn) in one transaction
     * @param token The token address
     * @param user The trader/user address
     * @param treasury The treasury fee amount
     * @param cashback The cashback amount
     * @param burn The burn fee amount
     */
    function depositFees(
        address token,
        address user,
        uint256 treasury,
        uint256 cashback,
        uint256 burn
    ) external onlyRole(ROUTER_ROLE) {
        require(user != address(0), RewardsEngine__ZeroAddress());

        uint256 totalAmount = treasury + cashback + burn;
        require(totalAmount != 0, RewardsEngine__ZeroAmount());

        IERC20(token).safeTransferFrom(msg.sender, address(this), totalAmount);

        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();

        if (treasury != 0) {
            $.treasuryBalances[token] += treasury;
        }

        if (cashback != 0 || burn != 0) {
            _trackUserToken(user, token);

            if (cashback != 0) {
                $.cashbackBalances[user][token] += cashback;
            }

            if (burn != 0) {
                $.burnBalances[user][token] += burn;
            }
        }

        emit FeesDeposited(token, user, treasury, cashback, burn);
    }

    /**
     * @notice Claim all user cashback and burn all accumulated burn fees for all tokens
     * @param minCashbackOutput The minimum acceptable output in native coins for cashback (for slippage protection)
     * @param minBurnOutput The minimum acceptable output in native coins for burn (for slippage protection)
     * @param deadline The swap deadline timestamp
     * @return totalNative The total amount of native coins received
     */
    function claim(
        uint256 minCashbackOutput,
        uint256 minBurnOutput,
        uint256 deadline
    ) external nonReentrant returns (uint256 totalNative) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        address[] memory tokens = $.userTokens[msg.sender];
        require(tokens.length != 0, RewardsEngine__NoTokens());

        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            uint256 userCashback = $.cashbackBalances[msg.sender][token];
            uint256 userBurn = $.burnBalances[msg.sender][token];

            if (userCashback != 0 || userBurn != 0) {
                uint256 cashbackNative;
                uint256 burnNative;

                // Apply boost if available
                (userCashback, userBurn) = _applyBoost(msg.sender, userCashback, userBurn);

                if (userCashback != 0) {
                    delete $.cashbackBalances[msg.sender][token];
                    cashbackNative = _swapAndTransfer(token, userCashback, msg.sender, minCashbackOutput, deadline);
                }

                if (userBurn != 0) {
                    delete $.burnBalances[msg.sender][token];
                    burnNative = _swapAndTransfer(token, userBurn, address(0), minBurnOutput, deadline);
                }

                delete $.userHasToken[msg.sender][tokens[i]];

                totalNative += cashbackNative + burnNative;
                emit TokenBalanceWithdrawn(msg.sender, token, userCashback, userBurn, cashbackNative, burnNative);
            }
        }

        require(totalNative != 0, RewardsEngine__ZeroAmount());

        delete $.userTokens[msg.sender];
    }

    /**
     * @notice Admin withdraws treasury fees (swapped to native)
     * @param token The token address
     * @param amount The amount to withdraw
     * @param minOutput The minimum acceptable output in native coins (for slippage protection)
     * @param to The recipient address
     * @param deadline The swap deadline timestamp
     */
    function withdrawTreasury(
        address token,
        uint256 amount,
        uint256 minOutput,
        address to,
        uint256 deadline
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(token != address(0) && to != address(0), RewardsEngine__ZeroAddress());
        require(amount != 0, RewardsEngine__ZeroAmount());

        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        // solhint-disable-next-line gas-strict-inequalities
        require(amount <= $.treasuryBalances[token], RewardsEngine__InsufficientBalance());

        $.treasuryBalances[token] -= amount;
        uint256 nativeAmount = _swapAndTransfer(token, amount, to, minOutput, deadline);

        emit TreasuryWithdrawn(token, amount, nativeAmount);
    }

    /**
     * @notice Get all tokens a user has balances in
     * @param user The user address
     * @return tokens Array of token addresses
     */
    function getUserTokens(address user) external view returns (address[] memory tokens) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        return $.userTokens[user];
    }

    /**
     * @notice Get user's cashback balance for a specific token
     * @param user The user address
     * @param token The token address
     * @return balance The cashback balance
     */
    function getUserCashback(address user, address token) external view returns (uint256 balance) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        return $.cashbackBalances[user][token];
    }

    /**
     * @notice Get treasury balance for a specific token
     * @param token The token address
     * @return balance The treasury balance
     */
    function getTreasuryBalance(address token) external view returns (uint256 balance) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        return $.treasuryBalances[token];
    }

    /**
     * @notice Get burn balance for a specific token
     * @param user The user address
     * @param token The token address
     * @return balance The burn balance
     */
    function getBurnBalance(address user, address token) external view returns (uint256 balance) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        return $.burnBalances[user][token];
    }

    /**
     * @notice Get both cashback and burn balances for a user for all tokens
     * @param user The user address
     * @return balances Array of RecipientBalance structs
     */
    function getUserBalances(address user) external view returns (RecipientBalance[] memory) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        address[] memory tokens = $.userTokens[user];
        RecipientBalance[] memory balances = new RecipientBalance[](tokens.length);

        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            balances[i] = RecipientBalance({
                cashback: $.cashbackBalances[user][token],
                burn: $.burnBalances[user][token]
            });
        }

        return balances;
    }

    /**
     * @notice Get user's total cashback and burn balances converted to native coins
     * @param user The user address
     * @return totalBalances RecipientBalance struct with total cashback and burn in native coins
     */
    function getUserNativeBalance(address user) external view returns (RecipientBalance memory) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        address[] memory tokens = $.userTokens[user];
        RecipientBalance memory totalBalances;

        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            uint256 userCashback = $.cashbackBalances[user][token];
            uint256 userBurn = $.burnBalances[user][token];

            (userCashback, userBurn) = _applyBoost(user, userCashback, userBurn);

            if (userCashback != 0) {
                totalBalances.cashback += _getAmountInNative(token, userCashback);
            }
            if (userBurn != 0) {
                totalBalances.burn += _getAmountInNative(token, userBurn);
            }
        }

        return totalBalances;
    }

    /**
     * @notice Get comprehensive boost information for UI display
     * @param user The user address
     * @return info BoostInfo struct with all boost-related data in native coins
     */
    function getBoostInfo(address user) external view returns (BoostInfo memory info) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        address[] memory tokens = $.userTokens[user];

        info.currentBoostBps = $.boostManager.getUserBoost(user);
        info.maxBoostBps = 2500; // 25%

        for (uint256 i; i < tokens.length; ++i) {
            address token = tokens[i];
            uint256 userCashback = $.cashbackBalances[user][token];
            uint256 userBurn = $.burnBalances[user][token];

            info.beforeBoost.cashback += _getAmountInNative(token, userCashback);
            info.beforeBoost.burn += _getAmountInNative(token, userBurn);

            (uint256 currentCashback, uint256 currentBurn) = _applyBoostWithBps(
                userCashback,
                userBurn,
                info.currentBoostBps
            );
            info.withCurrentBoost.cashback += _getAmountInNative(token, currentCashback);
            info.withCurrentBoost.burn += _getAmountInNative(token, currentBurn);

            (uint256 maxCashback, uint256 maxBurn) = _applyBoostWithBps(userCashback, userBurn, info.maxBoostBps);
            info.withMaxBoost.cashback += _getAmountInNative(token, maxCashback);
            info.withMaxBoost.burn += _getAmountInNative(token, maxBurn);
        }
    }

    /**
     * @notice Internal function to swap tokens to native coins
     * @param token The token to swap
     * @param amount The amount to swap
     * @param recipient The recipient of native coins
     * @param minOutput The minimum acceptable output in native coins (for slippage protection)
     * @param deadline The swap deadline timestamp
     * @return nativeAmount The amount of native coins received
     */
    function _swapAndTransfer(
        address token,
        uint256 amount,
        address recipient,
        uint256 minOutput,
        uint256 deadline
    ) internal virtual returns (uint256) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        if (token == $.wzen) {
            IWZEN($.wzen).withdraw(amount);
            _safeTransferZEN(recipient, amount);
            return amount;
        }

        IERC20(token).forceApprove(address($.router), amount);

        address[] memory path = new address[](2);
        path[0] = token;
        path[1] = $.wzen;

        uint256 balanceBefore = IERC20($.wzen).balanceOf(address(this));

        $.router.swapExactTokensForTokens(
            IRouter.SwapExactTokensForTokensParams({
                amountIn: amount,
                amountOutMin: minOutput,
                path: path,
                to: address(this),
                deadline: deadline
            })
        );

        uint256 nativeAmount = IERC20($.wzen).balanceOf(address(this)) - balanceBefore;
        IWZEN($.wzen).withdraw(nativeAmount);
        _safeTransferZEN(recipient, nativeAmount);

        return nativeAmount;
    }

    /**
     * @notice Internal function to track tokens for a user
     * @param user The user address
     * @param token The token address
     */
    function _trackUserToken(address user, address token) internal {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        if (!$.userHasToken[user][token]) {
            $.userTokens[user].push(token);
            $.userHasToken[user][token] = true;
        }
    }

    /**
     * @notice Internal function to safely transfer native coins
     * @param to The recipient address
     * @param value The amount to transfer
     */
    function _safeTransferZEN(address to, uint256 value) internal {
        (bool success, ) = to.call{value: value}("");
        require(success, RewardsEngine__TransferFailed());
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
     * @notice Internal helper to get token amount in native coin equivalent
     * @param token The token address
     * @param amount The token amount
     * @return nativeAmount The equivalent in native coins
     */
    function _getAmountInNative(address token, uint256 amount) internal view returns (uint256 nativeAmount) {
        if (amount == 0) {
            return 0;
        }

        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();

        if (token == $.wzen) {
            return amount;
        }

        address[] memory path = new address[](2);
        path[0] = token;
        path[1] = $.wzen;

        uint256[] memory amounts = $.router.getAmountsOut(amount, path);
        return amounts[1];
    }

    /**
     * @notice Apply boost to user balances (gets user's current boost from BoostManager)
     * @param user The user address
     * @param cashback The cashback amount
     * @param burn The burn amount
     * @return newCashback The cashback amount after boost
     * @return newBurn The burn amount after boost
     */
    function _applyBoost(
        address user,
        uint256 cashback,
        uint256 burn
    ) internal view returns (uint256 newCashback, uint256 newBurn) {
        ZendexRewardsEngineStorage storage $ = _rewardsEngineStorage();
        uint256 boostBps = $.boostManager.getUserBoost(user);
        return _applyBoostWithBps(cashback, burn, boostBps);
    }

    /**
     * @notice Apply specific boost percentage to balances
     * @param cashback The cashback amount
     * @param burn The burn amount
     * @param boostBps The boost percentage in basis points
     * @return newCashback The cashback amount after boost
     * @return newBurn The burn amount after boost
     */
    function _applyBoostWithBps(
        uint256 cashback,
        uint256 burn,
        uint256 boostBps
    ) internal pure returns (uint256 newCashback, uint256 newBurn) {
        if (boostBps == 0 || burn == 0) {
            return (cashback, burn);
        }

        uint256 boostedAmount = (burn * boostBps) / BASIS_POINTS;
        if (boostedAmount > burn) {
            boostedAmount = burn;
        }

        newCashback = cashback + boostedAmount;
        newBurn = burn - boostedAmount;
    }

    /**
     * @notice Accessor for staking storage
     * @return $ The staking storage struct
     */
    // solhint-disable-next-line use-natspec
    function _rewardsEngineStorage() internal pure returns (ZendexRewardsEngineStorage storage $) {
        // solhint-disable-next-line no-inline-assembly
        assembly {
            $.slot := _REWARDS_ENGINE_STORAGE_SLOT
        }
    }
}
