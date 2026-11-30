# SentinelLP Contracts

Smart contracts for [SentinelLP](https://github.com/semi1390/sentinellp), an AI keeper that monitors Uniswap v3 liquidity positions and rebalances them when they drift out of range.

Live app: https://sentinellp-app.vercel.app · Frontend: [sentinellp-app](https://github.com/semi1390/sentinellp-app) · Agent: [sentinellp](https://github.com/semi1390/sentinellp)

## SentinelLPOperator

`contracts/SentinelLPOperator.sol` lets users opt in to automated rebalancing without giving up custody.

1. The user calls `register()`. It's free; no deposit.
2. The user approves the operator contract on Uniswap's position manager (`setApprovalForAll`).
3. The SentinelLP agent watches positions off-chain. When one leaves its range and a rebalance is worth the gas, it calls `executeRebalance()` through KeeperHub.
4. The contract runs `decreaseLiquidity → collect → mint` and the new position NFT goes straight back to the user's wallet. A small ETH fee is charged only when a rebalance happens.

| Function | Who calls it | What it does |
|---|---|---|
| `register()` / `deregister()` | User | Opt in or out |
| `executeRebalance(...)` | Agent | Close the old range and mint the new one for the user |
| `getRegisteredUsers()`, `getRebalanceCount()`, `getRebalanceHistory(i)`, `isUserApproved(user)` | Anyone | Read state |
| `setRebalanceFee`, `setAgent`, `withdrawFees` | Owner | Admin |

Events: `UserRegistered`, `UserDeregistered`, `RebalanceExecuted`, `AgentUpdated`, `FeeUpdated`.

### Deployments

| Network | Address |
|---|---|
| Ethereum mainnet | `0x2734C05486aEe0f40948a6565F66Ed3B20fE4015` |
| Sepolia | `0xAa1f24C091c0A44EE4A8afF41a7653916399C59d` |

## Development

Built with Hardhat 3, `ethers` and Hardhat Ignition. `Counter.sol` and its tests are the Hardhat sample kept for reference.

```bash
npm install
npx hardhat test
npx hardhat keystore set SEPOLIA_PRIVATE_KEY
npx hardhat ignition deploy --network sepolia ignition/modules/SentinelLP.ts
```

`scripts/send-op-tx.ts` sends a test transaction to the deployed operator.
