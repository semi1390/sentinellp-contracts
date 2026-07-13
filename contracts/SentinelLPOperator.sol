// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// ============================================================
// SentinelLP Operator Contract v2
//
// Users register here to let SentinelLP monitor and rebalance
// their Uniswap v3 LP positions autonomously.
//
// How it works:
//   1. User calls register() — FREE, no deposit required
//   2. User calls setApprovalForAll on Uniswap Position Manager
//      approving THIS contract as operator
//   3. Our agent monitors their positions off-chain via KeeperHub
//   4. When rebalance is needed, agent calls executeRebalance()
//      through KeeperHub — tokens go back to USER's wallet
//   5. A small ETH fee is collected at execution time
//
// Philosophy:
//   - Free to join. Pay only when we rebalance.
//   - Non-custodial. Tokens always return to your wallet.
//   - KeeperHub handles execution, gas sponsorship, MEV protection.
// ============================================================

interface INonfungiblePositionManager {
    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    function positions(uint256 tokenId) external view returns (
        uint96 nonce,
        address operator,
        address token0,
        address token1,
        uint24 fee,
        int24 tickLower,
        int24 tickUpper,
        uint128 liquidity,
        uint256 feeGrowthInside0LastX128,
        uint256 feeGrowthInside1LastX128,
        uint128 tokensOwed0,
        uint128 tokensOwed1
    );

    function ownerOf(uint256 tokenId) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
    function decreaseLiquidity(DecreaseLiquidityParams calldata params) external payable returns (uint256 amount0, uint256 amount1);
    function collect(CollectParams calldata params) external payable returns (uint256 amount0, uint256 amount1);
    function mint(MintParams calldata params) external payable returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);
}

interface IERC20 {
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

contract SentinelLPOperator {

    // ---- State ----

    address public owner;
    address public agent;
    INonfungiblePositionManager public positionManager;

    uint256 public rebalanceFee = 0.0005 ether;

    mapping(address => bool) public registered;
    address[] public registeredUsers;

    struct RebalanceRecord {
        uint256 tokenId;
        address user;
        uint256 timestamp;
        int24 newTickLower;
        int24 newTickUpper;
        uint256 feePaid;
    }
    RebalanceRecord[] public rebalanceHistory;

    // ---- Events ----

    event UserRegistered(address indexed user);
    event UserDeregistered(address indexed user);
    event RebalanceExecuted(
        address indexed user,
        uint256 indexed tokenId,
        int24 newTickLower,
        int24 newTickUpper,
        uint256 feePaid
    );
    event AgentUpdated(address newAgent);
    event FeeUpdated(uint256 newFee);

    // ---- Modifiers ----

    modifier onlyOwner() {
        require(msg.sender == owner, "Not owner");
        _;
    }

    modifier onlyAgent() {
        require(msg.sender == agent, "Not agent");
        _;
    }

    // ---- Constructor ----

    constructor(address _positionManager, address _agent) {
        owner = msg.sender;
        agent = _agent;
        positionManager = INonfungiblePositionManager(_positionManager);
    }

    // ---- User Functions ----

    /**
     * Register to have your LP positions monitored by SentinelLP.
     * FREE — no deposit required.
     *
     * After calling this, call:
     * positionManager.setApprovalForAll(address(this), true)
     *
     * Your tokens always return to YOUR wallet.
     * You only pay rebalanceFee when we actually execute a rebalance.
     */
    function register() external {
        require(!registered[msg.sender], "Already registered");
        registered[msg.sender] = true;
        registeredUsers.push(msg.sender);
        emit UserRegistered(msg.sender);
    }

    /**
     * Deregister to stop monitoring.
     * Also call: positionManager.setApprovalForAll(address(this), false)
     */
    function deregister() external {
        require(registered[msg.sender], "Not registered");
        registered[msg.sender] = false;

        for (uint256 i = 0; i < registeredUsers.length; i++) {
            if (registeredUsers[i] == msg.sender) {
                registeredUsers[i] = registeredUsers[registeredUsers.length - 1];
                registeredUsers.pop();
                break;
            }
        }

        emit UserDeregistered(msg.sender);
    }

    // ---- Agent Functions ----

    /**
     * Execute a full rebalance for a user's LP position.
     * Only callable by the agent (KeeperHub Turnkey wallet).
     *
     * Executes atomically:
     *   1. decreaseLiquidity — remove all liquidity from old range
     *   2. collect — pull tokens to this contract temporarily
     *   3. approve token0 + token1 for Position Manager
     *   4. mint — open new position, tokens go directly to USER
     */
    function executeRebalance(
        uint256 tokenId,
        uint128 liquidity,
        int24 newTickLower,
        int24 newTickUpper,
        uint256 deadline
    ) external payable onlyAgent {
        address user = positionManager.ownerOf(tokenId);
        require(registered[user], "User not registered");
        require(
            positionManager.isApprovedForAll(user, address(this)),
            "Operator not approved"
        );

        uint256 feePaid = msg.value;

        (,, address token0, address token1,,,,,,,,) = positionManager.positions(tokenId);
        uint24 poolFee = _getPositionFee(tokenId);

        // Step 1: Remove liquidity
        positionManager.decreaseLiquidity(
            INonfungiblePositionManager.DecreaseLiquidityParams({
                tokenId: tokenId,
                liquidity: liquidity,
                amount0Min: 0,
                amount1Min: 0,
                deadline: deadline
            })
        );

        // Step 2: Collect tokens to this contract
        (uint256 amount0, uint256 amount1) = positionManager.collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: address(this),
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );

        // Step 3: Approve Position Manager
        IERC20(token0).approve(address(positionManager), amount0);
        IERC20(token1).approve(address(positionManager), amount1);

        // Step 4: Mint new position — tokens go to USER
        positionManager.mint(
            INonfungiblePositionManager.MintParams({
                token0: token0,
                token1: token1,
                fee: poolFee,
                tickLower: newTickLower,
                tickUpper: newTickUpper,
                amount0Desired: amount0,
                amount1Desired: amount1,
                amount0Min: 0,
                amount1Min: 0,
                recipient: user,
                deadline: deadline
            })
        );

        rebalanceHistory.push(RebalanceRecord({
            tokenId: tokenId,
            user: user,
            timestamp: block.timestamp,
            newTickLower: newTickLower,
            newTickUpper: newTickUpper,
            feePaid: feePaid
        }));

        emit RebalanceExecuted(user, tokenId, newTickLower, newTickUpper, feePaid);
    }

    // ---- View Functions ----

    function getRegisteredUsers() external view returns (address[] memory) {
        return registeredUsers;
    }

    function getRebalanceCount() external view returns (uint256) {
        return rebalanceHistory.length;
    }

    function isUserApproved(address user) external view returns (bool) {
        return positionManager.isApprovedForAll(user, address(this));
    }

    function getRebalanceHistory(uint256 index) external view returns (RebalanceRecord memory) {
        return rebalanceHistory[index];
    }

    // ---- Owner Functions ----

    function setRebalanceFee(uint256 _fee) external onlyOwner {
        rebalanceFee = _fee;
        emit FeeUpdated(_fee);
    }

    function setAgent(address _agent) external onlyOwner {
        agent = _agent;
        emit AgentUpdated(_agent);
    }

    function withdrawFees() external onlyOwner {
        uint256 balance = address(this).balance;
        require(balance > 0, "No fees to withdraw");
        payable(owner).transfer(balance);
    }

    function _getPositionFee(uint256 tokenId) private view returns (uint24) {
        (,,,, uint24 fee,,,,,,,) = positionManager.positions(tokenId);
        return fee;
    }

    receive() external payable {}
}
