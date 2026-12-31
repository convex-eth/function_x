// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {DeployReplacement} from "../script/DeployReplacement.s.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {PoolRegistry} from "../src/boosting/PoolRegistry.sol";
import {PoolManager} from "../src/boosting/PoolManager.sol";
import {FeeRegistry} from "../src/boosting/FeeRegistry.sol";
import {IProxyVault} from "../src/interfaces/IProxyVault.sol";
import {StakingProxyBase} from "../src/boosting/StakingProxyBase.sol";
import {StakingProxyRebalancePool} from "../src/boosting/StakingProxyRebalancePool.sol";

interface IBoosterOwner {
    function execute(address target, bytes calldata data) external returns (bytes memory);
}

contract DeployReplacementTest is Test {
    FxnVoterProxy constant PROXY = FxnVoterProxy(0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881);
    address immutable SENDER = address(this);
    address constant OPERATOR_A = 0x7c5EFe88EDEBA12DC87c8Ea36B6b3eca6070E43f;
    address constant OPERATOR_B = 0x947B7742C403f20e5FaCcDAc5E092C943E7D0277;
    address constant MINTER = 0xC8b194925D55d5dE9555AD1db74c149329F71DeF;

    function testRejectWrongChain() public {
        DeployReplacement script = new DeployReplacement();
        vm.chainId(31337);
        vm.expectRevert("mainnet only");
        script.run();
    }

    function _checkVault(StakingProxyBase impl, Booster old, IProxyVault.VaultType kind) internal view {
        assertEq(impl.feeRegistry(), old.feeRegistry());
        assertEq(impl.poolRegistry(), old.poolRegistry());
        assertEq(impl.fxnMinter(), MINTER);
        assertEq(uint256(impl.vaultType()), uint256(kind));
        assertEq(impl.vaultVersion(), kind == IProxyVault.VaultType.RebalancePool ? 3 : 2);
        assertEq(impl.owner(), address(0));
    }

    function testDeployThenSeparateGovernanceHandoff() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0);
        vm.createSelectFork(rpc, 26_740_309);
        vm.setEvmVersion("cancun");
        Booster old = Booster(PROXY.operator());
        PoolRegistry pools = PoolRegistry(old.poolRegistry());
        FeeRegistry fees = FeeRegistry(old.feeRegistry());
        uint256 count = pools.poolLength();
        address queue = fees.feeDeposit();
        DeployReplacement script = new DeployReplacement();
        uint256 nonce = vm.getNonce(SENDER);
        DeployReplacement.Deployment memory d = script.run();
        Booster next = d.booster;
        assertEq(address(next), vm.computeCreateAddress(SENDER, nonce));
        assertEq(address(d.erc20), vm.computeCreateAddress(SENDER, nonce + 1));
        assertEq(address(d.btcUSD), vm.computeCreateAddress(SENDER, nonce + 2));
        assertEq(address(d.cvxUSD), vm.computeCreateAddress(SENDER, nonce + 3));
        assertEq(next.owner(), SENDER);
        assertEq(next.pendingOwner(), old.owner());
        assertEq(address(d.poolManager), vm.computeCreateAddress(SENDER, nonce + 4));
        assertEq(next.poolManager(), address(d.poolManager));
        assertTrue(d.poolManager.useOpererators());
        assertTrue(d.poolManager.operators(OPERATOR_A), "missing first operator");
        assertTrue(d.poolManager.operators(OPERATOR_B), "missing second operator");
        assertFalse(d.poolManager.operators(SENDER));
        assertFalse(d.poolManager.operators(old.poolManager()));
        assertEq(d.poolManager.implementation(), address(0));
        assertEq(address(d.poolManager.poolRegistry()), address(pools));
        assertEq(d.poolManager.indexedPools(), count);
        _checkSeed(d.poolManager, pools, count);
        assertEq(next.rewardManager(), old.rewardManager());
        assertEq(next.feeToken(), old.feeToken());
        assertEq(next.feeDistro(), old.feeDistro());
        assertEq(next.feeQueue(), old.feeQueue());
        assertEq(next.boostFeeQueue(), address(0));
        assertEq(next.votingDelegate(), address(0));
        assertEq(next.proxy(), address(PROXY));
        assertEq(next.cvxfxn(), old.cvxfxn());
        assertEq(next.fxnDepositor(), PROXY.depositor());
        assertEq(next.feeRegistry(), address(fees));
        assertEq(next.poolRegistry(), address(pools));
        _checkVault(d.erc20, old, IProxyVault.VaultType.Erc20Basic);
        _checkVault(d.btcUSD, old, IProxyVault.VaultType.RebalancePool);
        _checkVault(d.cvxUSD, old, IProxyVault.VaultType.RebalancePool);
        (address btcImpl,,,,) = pools.poolInfo(25);
        (address cvxImpl,,,,) = pools.poolInfo(33);
        assertEq(StakingProxyRebalancePool(btcImpl).vaultVersion(), 2);
        assertEq(StakingProxyRebalancePool(cvxImpl).vaultVersion(), 2);
        assertEq(d.btcUSD.fxusd(), StakingProxyRebalancePool(btcImpl).fxusd());
        assertEq(d.cvxUSD.fxusd(), StakingProxyRebalancePool(cvxImpl).fxusd());
        assertFalse(old.isShutdown());
        assertEq(PROXY.operator(), address(old));
        assertEq(pools.operator(), address(old));
        assertEq(pools.poolLength(), count);
        assertEq(fees.feeDeposit(), queue);
        assertEq(fees.totalFees(), 1700);

        _activate(old, next, pools, queue);
        assertEq(pools.poolLength(), count);
        address vault = next.createVault(32);
        assertEq(vault, pools.vaultMap(32, address(this)));
        next.claimFees();
        next.claimBoostFees();
        _configureAndList(d, pools, old.poolManager());
    }

    function _checkSeed(PoolManager manager, PoolRegistry pools, uint256 count) internal view {
        for (uint256 pid; pid < count; ++pid) {
            (, address gauge,,, uint8 active) = pools.poolInfo(pid);
            if (active != 0) assertEq(manager.gaugeMap(gauge), pid + 1);
        }
    }

    function _configureAndList(DeployReplacement.Deployment memory d, PoolRegistry pools, address oldManager) internal {
        PoolManager manager = d.poolManager;
        IBoosterOwner core = IBoosterOwner(d.booster.owner());
        vm.prank(oldManager);
        vm.expectRevert("!operator");
        manager.addPool(38);
        vm.prank(OPERATOR_A);
        vm.expectRevert("!owner");
        manager.setOperator(oldManager, true);
        vm.prank(PROXY.owner());
        core.execute(address(manager), abi.encodeWithSelector(PoolManager.setImplementation.selector, address(d.erc20)));
        assertEq(manager.implementation(), address(d.erc20));
        uint256 count = pools.poolLength();
        vm.prank(OPERATOR_A);
        uint256 pid = manager.addPool(38);
        assertEq(pid, count);
        (address impl,,,,) = pools.poolInfo(pid);
        assertEq(impl, address(d.erc20));
        assertEq(pools.operator(), address(d.booster));
        address vault = d.booster.createVault(pid);
        assertEq(IProxyVault(vault).vaultVersion(), 2);
        assertEq(vault, pools.vaultMap(pid, address(this)));

        vm.prank(PROXY.owner());
        core.execute(address(d.booster), abi.encodeWithSelector(Booster.deactivatePool.selector, pid));
        assertEq(d.booster.poolManager(), address(manager));
        assertEq(pools.vaultMap(pid, address(this)), vault);
        vm.prank(OPERATOR_A);
        vm.expectRevert("!active");
        d.booster.createVault(pid);

        vm.prank(PROXY.owner());
        core.execute(address(manager), abi.encodeWithSelector(PoolManager.setOperator.selector, OPERATOR_A, false));
        vm.prank(OPERATOR_A);
        vm.expectRevert("!operator");
        manager.addPool(36);
        vm.prank(OPERATOR_B);
        uint256 secondPid = manager.addPool(36);
        assertEq(secondPid, count + 1);
    }

    function _activate(Booster old, Booster next, PoolRegistry pools, address queue) internal {
        IBoosterOwner core = IBoosterOwner(old.owner());
        vm.startPrank(PROXY.owner());
        core.execute(address(next), abi.encodeWithSelector(Booster.acceptPendingOwner.selector));
        core.execute(address(old), abi.encodeWithSelector(Booster.shutdownSystem.selector));
        PROXY.setOperator(address(next));
        assertEq(pools.operator(), address(old));
        core.execute(address(next), abi.encodeWithSelector(Booster.claimOperatorRoles.selector));
        core.execute(address(next), abi.encodeWithSelector(Booster.setPoolFeeDeposit.selector, queue));
        vm.stopPrank();
        assertEq(next.owner(), address(core));
        assertEq(PROXY.operator(), address(next));
        assertEq(pools.operator(), address(next));
        assertEq(next.boostFeeQueue(), queue);
    }
}
