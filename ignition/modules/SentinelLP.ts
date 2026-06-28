import { buildModule } from "@nomicfoundation/hardhat-ignition/modules";

const POSITION_MANAGER_SEPOLIA = "0x1238536071E1c677A632429e3655c799b22cDA52";
const AGENT_ADDRESS = "0x117D6082EcBA4b752ED9e2739BFF695cA64F2d7d";

export default buildModule("SentinelLPModule", (m) => {
  const positionManager = m.getParameter("positionManager", POSITION_MANAGER_SEPOLIA);
  const agent = m.getParameter("agent", AGENT_ADDRESS);

  const sentinelLP = m.contract("SentinelLPOperator", [positionManager, agent]);

  return { sentinelLP };
});