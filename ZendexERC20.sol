// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IZendexERC20} from "./interfaces/IZendexERC20.sol";

/**
 * @title ZendexERC20
 * @author lumos-codes-dev
 * @notice Implementation of the Zendex ERC20 token
 */
contract ZendexERC20 is IZendexERC20 {
    /// @notice Name of the token
    string public constant name = "Zendex"; // solhint-disable-line const-name-snakecase

    /// @notice Symbol of the token
    string public constant symbol = "ZDX"; // solhint-disable-line const-name-snakecase

    /// @notice Number of decimals the token uses
    uint8 public constant decimals = 18; // solhint-disable-line const-name-snakecase

    /// @notice Total supply of the token
    uint256 public totalSupply;

    /// @notice Mapping from address to balance
    mapping(address => uint256) public balanceOf;

    /// @notice Mapping from owner to spender to allowance amount
    mapping(address => mapping(address => uint256)) public allowance;

    /// @notice EIP-712 Domain Separator
    // solhint-disable-next-line var-name-mixedcase,use-natspec
    bytes32 public DOMAIN_SEPARATOR;

    /// @notice Permit typehash
    /// @dev keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 public constant PERMIT_TYPEHASH = 0x6e71edae12b1b97f4d1f60370fef10105fa2faae0126114a169c64845d6126c9; // solhint-disable-line ordering, max-line-length

    /// @notice Mapping from owner to nonce
    mapping(address => uint256) public nonces;

    /**
     * @notice Constructor to initialize the domain separator
     */
    constructor() {
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(
                // solhint-disable-next-line gas-small-strings
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes("1")),
                block.chainid,
                address(this)
            )
        );
    }

    /**
     * @notice Internal function to mint tokens
     * @param to Address to mint tokens to
     * @param value Amount of tokens to mint
     */
    function _mint(address to, uint256 value) internal {
        totalSupply += value;
        balanceOf[to] += value;
        emit Transfer(address(0), to, value);
    }

    /**
     * @notice Internal function to burn tokens
     * @param from Address to burn tokens from
     * @param value Amount of tokens to burn
     */
    function _burn(address from, uint256 value) internal {
        balanceOf[from] -= value;
        totalSupply -= value;
        emit Transfer(from, address(0), value);
    }

    /**
     * @notice Internal function to approve tokens
     * @param owner Address of the token owner
     * @param spender Address of the spender
     * @param value Amount of tokens to approve
     */
    function _approve(address owner, address spender, uint256 value) private {
        allowance[owner][spender] = value;
        emit Approval(owner, spender, value);
    }

    /**
     * @notice Internal function to transfer tokens
     * @param from Address to transfer tokens from
     * @param to Address to transfer tokens to
     * @param value Amount of tokens to transfer
     */
    function _transfer(address from, address to, uint256 value) private {
        balanceOf[from] -= value;
        balanceOf[to] += value;
        emit Transfer(from, to, value);
    }

    /**
     * @notice Approve spender to spend value tokens on behalf of msg.sender
     * @param spender Address of the spender
     * @param value Amount of tokens to approve
     * @return success True if approval is successful
     */
    function approve(address spender, uint256 value) external returns (bool) {
        _approve(msg.sender, spender, value);
        return true;
    }

    /**
     * @notice Transfer value tokens to address to
     * @param to Address of the receiver
     * @param value Amount of tokens to transfer
     * @return success True if transfer is successful
     */
    function transfer(address to, uint256 value) external returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    /**
     * @notice Transfer value tokens from address from to address to
     * @param from Address of the sender
     * @param to Address of the receiver
     * @param value Amount of tokens to transfer
     * @return success True if transfer is successful
     */
    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) {
            allowance[from][msg.sender] -= value;
        }
        _transfer(from, to, value);
        return true;
    }

    /**
     * @notice Permit function to approve spender via signature
     * @param owner Address of the token owner
     * @param spender Address of the spender
     * @param value Amount of tokens to approve
     * @param deadline Expiration time of the permit
     * @param v Recovery byte of the signature
     * @param r Half of the ECDSA signature pair
     * @param s Half of the ECDSA signature pair
     */
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        // solhint-disable-next-line gas-strict-inequalities
        require(deadline >= block.timestamp, SignatureExpired());
        bytes32 digest = keccak256(
            abi.encodePacked(
                "\x19\x01",
                DOMAIN_SEPARATOR,
                // solhint-disable-next-line gas-increment-by-one
                keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, nonces[owner]++, deadline))
            )
        );
        address recoveredAddress = ecrecover(digest, v, r, s);
        require(recoveredAddress != address(0) && recoveredAddress == owner, InvalidSignature());
        _approve(owner, spender, value);
    }
}
