// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Script} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {FeeRegistry} from "../src/boosting/FeeRegistry.sol";
import {PoolRegistry} from "../src/boosting/PoolRegistry.sol";
import {PoolManager} from "../src/boosting/PoolManager.sol";
import {StakingProxyERC20} from "../src/boosting/StakingProxyERC20.sol";
import {StakingProxyRebalancePool} from "../src/boosting/StakingProxyRebalancePool.sol";
import {IFxnTokenMinter} from "../src/interfaces/IFxnTokenMinter.sol";

/// Stage replacements only. No calls to change the current system or register pools.
contract DeployReplacement is Script {
    FxnVoterProxy constant PROXY = FxnVoterProxy(0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881);
    Booster constant OLD = Booster(0xAffe966B27ba3E4Ebb8A0eC124C7b7019CC762f8);
    address constant CORE = 0xCC07e8BA6bc8aeb18C4AE110C3Da9c7Dce4A3e74;
    address constant MULTISIG = 0xa3C5A1e09150B75ff251c1a7815A07182c3de2FB;
    address constant MANAGER = 0xe7Ac460137CCD6173DB6992529013D672d4F0087;
    address constant DEPOSITOR = 0x56B3c8eF8A095f8637B6A84942aA898326B82b91;
    address constant CVXFXN = 0x183395DbD0B5e93323a7286D1973150697FFFCB3;
    address constant POOLS = 0xdB95d646012bB87aC2E6CD63eAb2C42323c1F5AF;
    address constant FEES = 0x4f258feCc91b2ff162cA702c2Bd9ABf2AF089611;
    address constant MINTER = 0xC8b194925D55d5dE9555AD1db74c149329F71DeF;
    address constant FEE_TOKEN = 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0;
    address constant DISTRO = 0xd116513EEa4Efe3908212AfBAeFC76cb29245681;
    address constant QUEUE = 0x35b6d13B334a428B894Eaeae2fb2A7FE22FFa7a0;
    address constant BOOST_QUEUE = 0x8133F7D5CD1A1E184228C373F5bEFa98Fa01395D;
    address constant BTC_USD = 0x9D11ab23d33aD026C466CE3c124928fDb69Ba20E;
    address constant CVX_USD = 0x9f0D5E33617A1Db6f1CBd5580834422684f09269;

    struct Deployment {
        Booster booster;
        StakingProxyERC20 erc20;
        StakingProxyRebalancePool btcUSD;
        StakingProxyRebalancePool cvxUSD;
        PoolManager poolManager;
    }

    function run() external returns (Deployment memory d) {
        _preflight();
        require(msg.sender != DEFAULT_SENDER && msg.sender != address(0), "specify --sender");
        address[] memory poolOperators = new address[](2);
        poolOperators[0] = 0x7c5EFe88EDEBA12DC87c8Ea36B6b3eca6070E43f;
        poolOperators[1] = 0x947B7742C403f20e5FaCcDAc5E092C943E7D0277;
        uint256 nonce = vm.getNonce(msg.sender);
        vm.startBroadcast(msg.sender);
        // Keep the five CREATEs consecutive, before any configuration transactions.
        d.booster = new Booster(address(PROXY), DEPOSITOR, CVXFXN, POOLS, FEES);
        d.erc20 = new StakingProxyERC20(POOLS, FEES, MINTER);
        d.btcUSD = new StakingProxyRebalancePool(POOLS, FEES, MINTER, BTC_USD);
        d.cvxUSD = new StakingProxyRebalancePool(POOLS, FEES, MINTER, CVX_USD);
        d.poolManager = new PoolManager(poolOperators);
        d.booster.setFeeToken(FEE_TOKEN, DISTRO);
        d.booster.setFeeQueue(QUEUE);
        d.booster.setPoolManager(address(d.poolManager));
        d.booster.setRewardManager(MANAGER);
        d.booster.setPendingOwner(CORE);
        vm.stopBroadcast();

        require(d.booster.owner() == msg.sender && d.booster.pendingOwner() == CORE, "owner staging");
        require(d.booster.boostFeeQueue() == address(0) && d.booster.votingDelegate() == address(0), "unexpected role");
        require(d.booster.poolManager() == address(d.poolManager) && d.poolManager.useOpererators(), "pool manager");
        require(address(d.poolManager.gaugeController()) == IFxnTokenMinter(MINTER).controller(), "controller");
        require(
            d.poolManager.operators(poolOperators[0]) && d.poolManager.operators(poolOperators[1]), "pool operators"
        );
        if (vm.isContext(VmSafe.ForgeContext.ScriptGroup)) _writePlan(d, nonce, poolOperators);
    }

    function _preflight() internal view {
        require(block.chainid == 1, "mainnet only");
        require(PROXY.operator() == address(OLD) && OLD.proxy() == address(PROXY) && !OLD.isShutdown(), "operator");
        require(PROXY.owner() == MULTISIG && OLD.owner() == CORE && OLD.pendingOwner() == address(0), "owners");
        require(OLD.poolManager() == MANAGER && OLD.rewardManager() == MANAGER, "managers");
        require(PROXY.depositor() == DEPOSITOR && OLD.fxnDepositor() == DEPOSITOR && OLD.cvxfxn() == CVXFXN, "tokens");
        require(OLD.poolRegistry() == POOLS && PoolRegistry(POOLS).operator() == address(OLD), "pool registry");
        require(OLD.feeRegistry() == FEES && FeeRegistry(FEES).owner() == address(PROXY), "fee registry");
        require(OLD.feeToken() == FEE_TOKEN && OLD.feeDistro() == DISTRO && OLD.feeQueue() == QUEUE, "fee routing");
        require(OLD.boostFeeQueue() == BOOST_QUEUE && FeeRegistry(FEES).feeDeposit() == BOOST_QUEUE, "boost queue");
        require(IFxnTokenMinter(MINTER).token() == OLD.fxn(), "minter");
        require(BTC_USD.code.length > 0 && CVX_USD.code.length > 0, "missing wrapper");
    }

    // Forge executes this locally BEFORE sending any transactions. Never treat it as a receipt.
    function _writePlan(Deployment memory d, uint256 nonce, address[] memory poolOperators) internal {
        string memory key = "replacement";
        bool dry = vm.isContext(VmSafe.ForgeContext.ScriptDryRun);
        string memory path = string(
            abi.encodePacked(
                "deployments/", dry ? "dry-run-" : "plan-", vm.toString(msg.sender), "-", vm.toString(nonce), ".json"
            )
        );
        vm.createDir("deployments", true);
        if (!dry) require(!vm.exists(path), "plan already exists");
        vm.serializeUint(key, "chainId", block.chainid);
        vm.serializeUint(key, "simulationBlock", block.number);
        vm.serializeBool(key, "dryRun", dry);
        vm.serializeAddress(key, "sender", msg.sender);
        vm.serializeUint(key, "firstNonce", nonce);
        vm.serializeAddress(key, "previousBooster", address(OLD));
        vm.serializeAddress(key, "pendingOwner", CORE);
        vm.serializeAddress(key, "boostFeeQueueForActivation", BOOST_QUEUE);
        vm.serializeAddress(key, "booster", address(d.booster));
        vm.serializeAddress(key, "vault_erc", address(d.erc20));
        vm.serializeAddress(key, "vault_rebalance_btcusd", address(d.btcUSD));
        vm.serializeAddress(key, "vault_rebalance_cvxusd", address(d.cvxUSD));
        vm.serializeAddress(key, "poolManager", address(d.poolManager));
        string memory json = vm.serializeAddress(key, "poolOperators", poolOperators);
        vm.writeJson(json, path);
    }
}
