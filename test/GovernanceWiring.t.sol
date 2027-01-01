// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {FeeRegistry} from "../src/boosting/FeeRegistry.sol";
import {PoolManager} from "../src/boosting/PoolManager.sol";
import {PoolRegistry} from "../src/boosting/PoolRegistry.sol";
import {StakingProxyERC20} from "../src/boosting/StakingProxyERC20.sol";
import {IFxnGauge} from "../src/interfaces/IFxnGauge.sol";
import {IBoosterOwner} from "./DeployReplacement.t.sol";
import {IStableSwapNG} from "./PoolManagerFork.t.sol";

interface IMultiSendCallOnly {
    function multiSend(bytes calldata transactions) external payable;
}

/// @dev Activate the mainnet deployments in the Safe's execution context, without signatures.
/// Only the subsequent upgrade test deploys a hypothetical successor on the fork.
/// MAINNET_RPC_URL set: forge test --match-contract GovernanceWiringTest -vv prints the six Safe calls.
/// python3 script/export_governance.py reruns at the current head and exports a Transaction Builder file.
contract GovernanceWiringTest is Test {
    address constant SAFE = 0xa3C5A1e09150B75ff251c1a7815A07182c3de2FB;
    address constant CORE = 0xCC07e8BA6bc8aeb18C4AE110C3Da9c7Dce4A3e74;
    address constant MULTISEND = 0x40A2aCCbd92BCA938b02010E17A5b8929b49130D;
    FxnVoterProxy constant PROXY = FxnVoterProxy(0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881);
    Booster constant OLD = Booster(0xAffe966B27ba3E4Ebb8A0eC124C7b7019CC762f8);
    Booster constant NEXT = Booster(0xDA0D169558E8fC606D392E1dfc1F1335eC34A98E);
    PoolManager constant MANAGER = PoolManager(0x16F87739E9E3319D444143731d5ab9ad709c5433);
    PoolRegistry constant POOLS = PoolRegistry(0xdB95d646012bB87aC2E6CD63eAb2C42323c1F5AF);
    FeeRegistry constant FEES = FeeRegistry(0x4f258feCc91b2ff162cA702c2Bd9ABf2AF089611);
    address constant BOOST_QUEUE = 0x8133F7D5CD1A1E184228C373F5bEFa98Fa01395D;
    address constant ERC20_V2 = 0x2e8a234279a33a5fDe1014CaDbd22b81B228a7D3;
    address constant OPERATOR_A = 0x7c5EFe88EDEBA12DC87c8Ea36B6b3eca6070E43f;
    address constant OPERATOR_B = 0x947B7742C403f20e5FaCcDAc5E092C943E7D0277;

    struct Call {
        address to;
        bytes data;
    }

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        if (vm.envOr("FX_WIRING_LIVE", false)) {
            require(bytes(rpc).length != 0, "MAINNET_RPC_URL required");
            vm.createSelectFork(rpc);
        } else {
            vm.skip(bytes(rpc).length == 0);
            vm.createSelectFork(rpc, 26_756_919);
        }
        vm.setEvmVersion("cancun");
        assertEq(block.chainid, 1);
        // Safe v1.3.0 MultiSendCallOnly and the three reviewed replacements used by this batch.
        assertEq(MULTISEND.codehash, 0xa9865ac2d9c7a1591619b188c4d88167b50df6cc0c5327fcbd1c8c75f7c066ad);
        assertEq(address(NEXT).codehash, 0xb3c5200a0d51375fab5e19589d5b11ae6ab3eaf7bde7adbd7847d6b3ca57db24);
        assertEq(address(MANAGER).codehash, 0xb3fa86b995d3116be8e65cfaf54850645088f2a60eac5e924ebfaeb7f770760e);
        assertEq(ERC20_V2.codehash, 0x645c70fc334dd87375fdaf904250f091d49e57e563a07ddf1405a7972b672144);
        _assertStaged();
    }

    function _assertStaged() internal view {
        assertEq(PROXY.owner(), SAFE);
        assertEq(PROXY.operator(), address(OLD));
        assertEq(POOLS.operator(), address(OLD));
        assertEq(OLD.owner(), CORE);
        assertFalse(OLD.isShutdown());
        assertEq(NEXT.owner(), OPERATOR_A);
        assertEq(NEXT.pendingOwner(), CORE);
        assertFalse(NEXT.isShutdown());
        assertEq(NEXT.proxy(), address(PROXY));
        assertEq(NEXT.poolRegistry(), address(POOLS));
        assertEq(NEXT.feeRegistry(), address(FEES));
        assertEq(NEXT.poolManager(), address(MANAGER));
        assertEq(NEXT.boostFeeQueue(), address(0));
        assertEq(OLD.boostFeeQueue(), BOOST_QUEUE);
        assertEq(FEES.feeDeposit(), BOOST_QUEUE);
        assertEq(MANAGER.implementation(), address(0));
    }

    function _core(address target, bytes memory data) internal pure returns (Call memory) {
        return Call(CORE, abi.encodeWithSelector(IBoosterOwner.execute.selector, target, data));
    }

    function _calls() internal pure returns (Call[6] memory calls) {
        calls[0] = _core(address(NEXT), abi.encodeWithSelector(Booster.acceptPendingOwner.selector));
        calls[1] = _core(address(OLD), abi.encodeWithSelector(Booster.shutdownSystem.selector));
        // The Safe owns the voter proxy directly. CORE owns both Boosters.
        calls[2] = Call(address(PROXY), abi.encodeWithSelector(FxnVoterProxy.setOperator.selector, address(NEXT)));
        calls[3] = _core(address(NEXT), abi.encodeWithSelector(Booster.claimOperatorRoles.selector));
        calls[4] = _core(address(NEXT), abi.encodeWithSelector(Booster.setPoolFeeDeposit.selector, BOOST_QUEUE));
        calls[5] = _core(address(MANAGER), abi.encodeWithSelector(PoolManager.setImplementation.selector, ERC20_V2));
    }

    function _execute(Call[6] memory calls) internal returns (bool ok) {
        // Packed CALL / destination / zero wei / byte length / calldata. The Safe delegatecalls MultiSend.
        bytes memory packed;
        for (uint256 i; i < calls.length; ++i) {
            Call memory c = calls[i];
            packed = abi.encodePacked(packed, uint8(0), c.to, uint256(0), c.data.length, c.data);
        }
        vm.prank(SAFE, true);
        (ok,) = MULTISEND.delegatecall(abi.encodeWithSelector(IMultiSendCallOnly.multiSend.selector, packed));
    }

    function testGovernanceWiringAndNewPool() public {
        uint256 count = POOLS.poolLength();
        address legacy = POOLS.poolVaultList(32, 0);
        address user = StakingProxyERC20(legacy).owner();
        assertEq(POOLS.vaultMap(32, user), legacy);
        Call[6] memory calls = _calls();
        assertTrue(_execute(calls), "activation batch reverted");
        assertEq(NEXT.owner(), CORE);
        assertEq(NEXT.pendingOwner(), address(0));
        assertTrue(OLD.isShutdown());
        assertFalse(NEXT.isShutdown());
        assertEq(PROXY.operator(), address(NEXT));
        assertEq(POOLS.operator(), address(NEXT));
        assertEq(FEES.owner(), address(PROXY));
        assertEq(FEES.totalFees(), 1700);
        assertEq(FEES.feeDeposit(), BOOST_QUEUE);
        assertEq(NEXT.boostFeeQueue(), BOOST_QUEUE);
        assertEq(NEXT.feeQueue(), OLD.feeQueue());
        assertEq(NEXT.feeToken(), OLD.feeToken());
        assertEq(NEXT.feeDistro(), OLD.feeDistro());
        assertEq(NEXT.rewardManager(), OLD.rewardManager());
        assertEq(NEXT.votingDelegate(), address(0));
        assertEq(NEXT.poolManager(), address(MANAGER));
        assertEq(MANAGER.implementation(), ERC20_V2);
        assertTrue(MANAGER.useOpererators());
        assertTrue(MANAGER.operators(OPERATOR_A) && MANAGER.operators(OPERATOR_B));
        assertEq(POOLS.poolLength(), count);
        assertEq(POOLS.vaultMap(32, user), legacy);

        // Fork-only smoke tests. Never include these in the Safe export.
        NEXT.claimFees();
        NEXT.claimBoostFees();
        StakingProxyERC20 vault = _newPool(count);
        uint256 amount = _stake(vault);
        _exit(vault, amount);
        assertEq(POOLS.vaultMap(32, user), legacy);
        _printCalls(calls);
    }

    // Export only the outer transactions passed to MultiSend, never the test trace or inner calls.
    function _printCalls(Call[6] memory calls) internal {
        vm.serializeAddress("fork", "safe", SAFE);
        vm.serializeUint("fork", "chainId", block.chainid);
        vm.serializeUint("fork", "block", block.number);
        emit log_string(vm.serializeUint("fork", "createdAt", block.timestamp * 1000));
        for (uint256 i; i < calls.length; ++i) {
            emit log_string(string(
                    abi.encodePacked(
                        '{"to":"', vm.toString(calls[i].to), '","value":"0","data":"', vm.toString(calls[i].data), '"}'
                    )
                ));
        }
    }

    function testLastCallFailureRollsBackHandoff() public {
        Call[6] memory calls = _calls();
        bytes memory badTemplate = abi.encodeWithSelector(PoolManager.setImplementation.selector, address(1));
        calls[5] = _core(address(MANAGER), badTemplate);
        vm.expectCall(address(MANAGER), badTemplate);
        assertFalse(_execute(calls));
        _assertStaged();
    }

    function testSecondBoosterHandoffWithFundedVault() public {
        assertTrue(_execute(_calls()), "activation batch reverted");
        uint256 pid = POOLS.poolLength();
        StakingProxyERC20 vault = _newPool(pid);
        uint256 amount = _stake(vault);

        Booster successor = _replaceAgain();
        assertTrue(OLD.isShutdown() && NEXT.isShutdown(), "incumbents still running");
        assertFalse(successor.isShutdown());
        assertEq(successor.owner(), CORE);
        assertEq(successor.pendingOwner(), address(0));
        assertEq(PROXY.operator(), address(successor));
        assertEq(POOLS.operator(), address(successor));
        assertEq(successor.poolManager(), address(MANAGER));
        assertEq(successor.rewardManager(), NEXT.rewardManager());
        assertEq(successor.boostFeeQueue(), BOOST_QUEUE);
        assertEq(FEES.feeDeposit(), BOOST_QUEUE);
        assertEq(FEES.totalFees(), 1700);
        assertEq(POOLS.poolLength(), pid + 1);
        assertEq(POOLS.vaultMap(pid, address(this)), address(vault));
        assertEq(IFxnGauge(vault.gaugeAddress()).balanceOf(address(vault)), amount);
        _exit(vault, amount);

        // The same manager must follow the new operator without reconfiguration or reindexing.
        assertEq(MANAGER.implementation(), ERC20_V2);
        vm.prank(OPERATOR_B);
        vm.expectRevert("duplicate gauge");
        MANAGER.addPool(38);
        vm.prank(OPERATOR_B);
        uint256 nextPid = MANAGER.addPool(43);
        assertEq(nextPid, pid + 1);
        assertEq(MANAGER.indexedPools(), nextPid + 1);
        vm.expectRevert("!op auth");
        NEXT.createVault(nextPid);
        StakingProxyERC20 fresh = StakingProxyERC20(successor.createVault(nextPid));
        assertEq(POOLS.vaultMap(nextPid, address(this)), address(fresh));
        assertEq(fresh.vaultVersion(), 2);
        assertEq(fresh.gaugeAddress(), MANAGER.gaugeController().gauges(43));
        assertEq(IFxnGauge(fresh.gaugeAddress()).getStakerVoteOwner(address(fresh)), address(PROXY));
        assertEq(POOLS.vaultMap(pid, address(this)), address(vault));
    }

    // Fork only. Reuse the deployed manager, approved template and both registries.
    function _replaceAgain() internal returns (Booster successor) {
        successor = new Booster(address(PROXY), NEXT.fxnDepositor(), NEXT.cvxfxn(), address(POOLS), address(FEES));
        successor.setFeeToken(NEXT.feeToken(), NEXT.feeDistro());
        successor.setFeeQueue(NEXT.feeQueue());
        successor.setPoolManager(address(MANAGER));
        successor.setRewardManager(NEXT.rewardManager());
        successor.setPendingOwner(CORE);

        IBoosterOwner core = IBoosterOwner(CORE);
        vm.startPrank(SAFE);
        core.execute(address(successor), abi.encodeWithSelector(Booster.acceptPendingOwner.selector));
        vm.expectRevert("needs shutdown");
        PROXY.setOperator(address(successor));
        core.execute(address(NEXT), abi.encodeWithSelector(Booster.shutdownSystem.selector));
        vm.stopPrank();

        // Observe the gap between shutdown and rotation, without making it a live governance step.
        vm.prank(OPERATOR_B);
        vm.expectRevert("shutdown");
        MANAGER.addPool(43);

        vm.startPrank(SAFE);
        PROXY.setOperator(address(successor));
        assertEq(POOLS.operator(), address(NEXT));
        core.execute(address(successor), abi.encodeWithSelector(Booster.claimOperatorRoles.selector));
        core.execute(address(successor), abi.encodeWithSelector(Booster.setPoolFeeDeposit.selector, BOOST_QUEUE));
        vm.stopPrank();
        successor.claimFees();
        successor.claimBoostFees();
    }

    function _newPool(uint256 count) internal returns (StakingProxyERC20 vault) {
        // FX controller index, not Convex PID. The Safe is not a listing operator.
        vm.prank(SAFE);
        vm.expectRevert("!operator");
        MANAGER.addPool(38);
        vm.prank(OPERATOR_A);
        uint256 pid = MANAGER.addPool(38);
        assertEq(pid, count);
        assertEq(POOLS.poolLength(), count + 1);
        (address impl, address gauge, address token, address rewards, uint8 active) = POOLS.poolInfo(pid);
        assertEq(impl, ERC20_V2);
        assertEq(gauge, 0xA3c0f7360b922136cc8B89063BE1e8daF70427bD);
        assertEq(token, 0x851907CAC684797eee43669798D78004e269Cb5E);
        assertEq(active, 1);
        assertGt(rewards.code.length, 0);
        assertEq(MANAGER.gaugeMap(gauge), pid + 1);
        assertEq(MANAGER.indexedPools(), count + 1);
        vm.prank(OPERATOR_B);
        vm.expectRevert("duplicate gauge");
        MANAGER.addPool(38);

        vault = StakingProxyERC20(NEXT.createVault(pid));
        assertEq(POOLS.vaultMap(pid, address(this)), address(vault));
        assertEq(vault.vaultVersion(), 2);
        assertEq(vault.owner(), address(this));
        assertEq(vault.stakingToken(), token);
        assertEq(vault.gaugeAddress(), gauge);
        assertEq(vault.rewards(), rewards);
        assertEq(IFxnGauge(gauge).getStakerVoteOwner(address(vault)), address(PROXY));
        assertEq(IFxnGauge(gauge).rewardReceiver(address(vault)), address(this));
    }

    function _stake(StakingProxyERC20 vault) internal returns (uint256 amount) {
        IERC20 lp = IERC20(vault.stakingToken());
        IStableSwapNG pool = IStableSwapNG(address(lp));
        IERC20 frxUSD = IERC20(pool.coins(1));
        assertEq(address(frxUSD), 0xCAcd6fd266aF91b8AeD52aCCc382b4e165586E29);
        uint256[] memory amounts = new uint256[](2);
        amounts[1] = 1 ether;
        deal(address(frxUSD), address(this), amounts[1]);
        frxUSD.approve(address(pool), amounts[1]);
        amount = pool.add_liquidity(amounts, 0.98 ether);
        assertGt(amount, 0);
        assertEq(lp.balanceOf(address(this)), amount);
        lp.approve(address(vault), amount);
        vault.deposit(amount);
        assertEq(IFxnGauge(vault.gaugeAddress()).balanceOf(address(vault)), amount);
        assertEq(lp.balanceOf(address(this)), 0);
    }

    function _exit(StakingProxyERC20 vault, uint256 amount) internal {
        vault.getReward();
        vault.withdraw(amount);
        assertEq(IFxnGauge(vault.gaugeAddress()).balanceOf(address(vault)), 0);
        assertEq(IERC20(vault.stakingToken()).balanceOf(address(this)), amount);
    }
}
