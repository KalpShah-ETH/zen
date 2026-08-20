// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IZendexVault} from "./interfaces/IZendexVault.sol";

/**
 * @title Zendex Vault
 * @author lumos-codes-dev
 * @notice This contract manages the deposit, withdrawal, and liquidity provision of assets with zero-knowledge proofs.
 */
contract ZendexVault is AccessControl, ReentrancyGuard, IZendexVault {
    using SafeERC20 for IERC20;

    /// @notice Role identifier for the manager role
    bytes32 public constant MANAGER_ROLE = keccak256("MANAGER_ROLE");

    /// @notice Supported assets mapping
    mapping(Asset assetId => address asset) public assets;

    /**
     * @notice Initializes the ZendexVault contract
     * @param p Parameters for initializing the ZendexVault contract
     */
    constructor(InitializeParams memory p) {
        assets[Asset.ZEN] = p.zen;
        assets[Asset.USDT] = p.usdt;
        assets[Asset.USDC] = p.usdc;
        assets[Asset.DAI] = p.dai;

        _grantRole(DEFAULT_ADMIN_ROLE, p.admin);

        _grantRole(MANAGER_ROLE, p.vaultManager);
        _grantRole(MANAGER_ROLE, p.ammManager);
        _grantRole(MANAGER_ROLE, p.orderBookManager);
    }

    /**
     * @notice Release assets from the vault
     * @param token Address of the token to release
     * @param to Address to release the tokens to
     * @param amount Amount of tokens to release
     */
    function release(address token, address to, uint256 amount) external onlyRole(MANAGER_ROLE) nonReentrant {
        require(amount != 0, ZendexVault__ZeroAmount());
        // solhint-disable-next-line gas-strict-inequalities
        require(IERC20(token).balanceOf(address(this)) >= amount, ZendexVault__InsufficientBalance());
        IERC20(token).safeTransfer(to, amount);
    }

    /**
     * @notice Approve spender to spend value tokens on behalf of the vault
     * @param tokenId Asset identifier of the token
     * @param to Address of the spender
     * @param amount Amount of tokens to approve
     */
    function approve(Asset tokenId, address to, uint256 amount) external onlyRole(MANAGER_ROLE) {
        require(amount != 0, ZendexVault__ZeroAmount());
        // solhint-disable-next-line gas-strict-inequalities
        require(IERC20(assets[tokenId]).balanceOf(address(this)) >= amount, ZendexVault__InsufficientBalance());

        IERC20(assets[tokenId]).forceApprove(to, amount);
    }
}
