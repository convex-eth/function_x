// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {Booster} from "../src/Booster.sol";
import {PoolManager} from "../src/boosting/PoolManager.sol";
import {PoolRegistry} from "../src/boosting/PoolRegistry.sol";
import {MultiRewards} from "../src/boosting/MultiRewards.sol";
import {FeeRegistry} from "../src/boosting/FeeRegistry.sol";
import {StakingProxyBase} from "../src/boosting/StakingProxyBase.sol";
import {StakingProxyERC20} from "../src/boosting/StakingProxyERC20.sol";
import {StakingProxyRebalancePool} from "../src/boosting/StakingProxyRebalancePool.sol";
import {IGaugeController} from "../src/interfaces/IGaugeController.sol";
import {IVoterProxy} from "../src/interfaces/IVoterProxy.sol";
import {IProxyFactory} from "../src/interfaces/IProxyFactory.sol";

contract RegistrationGauge {
    address public controller;
    address public stakingToken;
    bool public isActive = true;
    address public voteOwner;

    constructor(address _controller, address _token) {
        controller = _controller;
        stakingToken = _token;
    }

    function getStakerVoteOwner(address) external view returns (address) {
        return voteOwner;
    }

    function disable() external {
        isActive = false;
    }

    function setVoteOwner(address _owner) external {
        voteOwner = _owner;
    }
}

contract PoolManagerTest is Test {
    address constant PROXY = 0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881;
    address constant CONTROLLER = 0xe60eB8098B34eD775ac44B1ddE864e098C6d7f37;
    address constant MINTER = 0xC8b194925D55d5dE9555AD1db74c149329F71DeF;
    address constant KEEPER = address(0xBEEF);
    address constant USER = address(0xCAFE);
    PoolRegistry pools;
    address fees;
    Booster booster;
    PoolManager manager;
    RegistrationGauge gauge;
    address implementation;

    function setUp() public {
        pools = new PoolRegistry();
        fees = address(new FeeRegistry());
        booster = new Booster(PROXY, address(0), address(0), address(pools), fees);
        vm.mockCall(PROXY, abi.encodeWithSelector(IVoterProxy.operator.selector), abi.encode(address(booster)));
        vm.prank(PROXY);
        pools.setOperator(address(booster));
        address rewards = address(new MultiRewards(address(pools)));
        booster.setPoolRewardImplementation(rewards);
        bytes[] memory clones = new bytes[](3);
        for (uint256 i; i < clones.length; ++i) {
            clones[i] = abi.encode(address(new MultiRewards(address(pools))));
        }
        vm.mockCalls(pools.proxyFactory(), abi.encodeWithSelector(IProxyFactory.clone.selector, rewards), clones);

        manager = new PoolManager(new address[](0));
        booster.setPoolManager(address(manager));
        implementation = address(new StakingProxyERC20(address(pools), fees, MINTER));
        gauge = new RegistrationGauge(CONTROLLER, address(this));
        vm.mockCall(CONTROLLER, abi.encodeWithSelector(IGaugeController.n_gauges.selector), abi.encode(int128(2)));
        _list(0, address(gauge), 0);
        manager.setImplementation(implementation);
    }

    function _list(uint256 index, address target, int128 kind) internal {
        vm.mockCall(CONTROLLER, abi.encodeWithSelector(IGaugeController.gauges.selector, index), abi.encode(target));
        vm.mockCall(CONTROLLER, abi.encodeWithSelector(IGaugeController.gauge_types.selector, target), abi.encode(kind));
    }

    function testRejectZeroAndDuplicateInitialOperators() public {
        address[] memory initial = new address[](2);
        initial[0] = KEEPER;
        vm.expectRevert("invalid operator");
        new PoolManager(initial);
        initial[1] = KEEPER;
        vm.expectRevert("invalid operator");
        new PoolManager(initial);
    }

    function testEmptyWhitelistCanBeOpenedAndClosed() public {
        assertTrue(manager.useOpererators());
        vm.expectRevert("!operator");
        manager.addPool(0); // Governance is not implicitly a listing operator.
        manager.setOperator(KEEPER, true);
        assertTrue(manager.operators(KEEPER));
        manager.setOperator(KEEPER, false);
        vm.prank(KEEPER);
        vm.expectRevert("!operator");
        manager.addPool(0);
        manager.setUseOperators(false);
        vm.prank(USER);
        uint256 pid = manager.addPool(0);
        assertEq(pid, 0);
        manager.setUseOperators(true);
        vm.prank(USER);
        vm.expectRevert("!operator");
        manager.addPool(1);
        assertEq(pools.poolLength(), 1);
    }

    function testOnlyCurrentGovernanceControlsImplementationAndOperators() public {
        manager.setOperator(KEEPER, true);
        vm.startPrank(KEEPER);
        vm.expectRevert("!owner");
        manager.setOperator(USER, true);
        vm.expectRevert("!owner");
        manager.setUseOperators(false);
        vm.expectRevert("!owner");
        manager.setImplementation(address(0));
        vm.expectRevert("!pool_auth");
        booster.addPool(implementation, address(gauge), address(this));
        vm.stopPrank();
        booster.setPendingOwner(USER);
        vm.prank(USER);
        booster.acceptPendingOwner();
        vm.expectRevert("!owner");
        manager.setUseOperators(false);
        vm.prank(USER);
        manager.setUseOperators(false);
        assertFalse(manager.useOpererators());
    }

    function testOnlyLiquidityGaugesEvenWhenPermissionless() public {
        // Even a compatible gauge ABI must not override a non-liquidity controller type.
        RegistrationGauge other = new RegistrationGauge(CONTROLLER, address(pools));
        manager.setUseOperators(false);
        for (int128 kind = 1; kind <= 3; ++kind) {
            _list(1, address(other), kind);
            vm.prank(USER);
            vm.expectRevert("unsupported type");
            manager.addPool(1);
        }
        address rebalance = _rebalanceImplementation();
        vm.expectRevert("wrong vault type");
        manager.setImplementation(rebalance);
        assertEq(pools.poolLength(), 0);
    }

    function testLiquidityImplementationCanBeUpdatedAndDisabled() public {
        RegistrationGauge other = new RegistrationGauge(CONTROLLER, address(pools));
        _list(1, address(other), 0);
        manager.setOperator(KEEPER, true);
        address next = address(new StakingProxyERC20(address(pools), fees, MINTER));
        manager.setImplementation(next);
        assertEq(manager.implementation(), next);
        vm.prank(KEEPER);
        uint256 pid = manager.addPool(1);
        (address impl, address staking, address token, address rewards, uint8 active) = pools.poolInfo(pid);
        assertEq(impl, next);
        assertEq(staking, address(other));
        assertEq(token, address(pools));
        assertEq(MultiRewards(rewards).poolId(), pid);
        assertEq(active, 1);
        manager.setImplementation(address(0));
        assertEq(manager.implementation(), address(0));
        (impl,,,,) = pools.poolInfo(pid);
        assertEq(impl, next);
        vm.prank(KEEPER);
        vm.expectRevert("invalid implementation");
        manager.addPool(1);
    }

    function _rebalanceImplementation() internal returns (address) {
        return address(new StakingProxyRebalancePool(address(pools), address(0), address(0), address(this)));
    }

    function testOnlyAcceptedOwnerCanListRebalanceWithoutReplacingManager() public {
        address rebalance = _rebalanceImplementation();
        vm.mockCall(address(gauge), abi.encodeWithSignature("asset()"), abi.encode(address(this)));
        manager.setOperator(KEEPER, true);
        manager.setUseOperators(false);
        booster.setVotingDelegate(KEEPER);
        booster.setPendingOwner(USER);
        vm.prank(USER);
        vm.expectRevert("!pool_auth");
        booster.addPool(rebalance, address(gauge), address(this));
        vm.prank(KEEPER);
        vm.expectRevert("!pool_auth");
        booster.addPool(rebalance, address(gauge), address(this));
        vm.prank(USER);
        booster.acceptPendingOwner();
        vm.expectRevert("!pool_auth");
        booster.addPool(rebalance, address(gauge), address(this));
        vm.startPrank(USER);
        vm.expectRevert("wrong asset");
        booster.addPool(rebalance, address(gauge), address(pools));
        vm.expectRevert("!pool_auth");
        booster.addPool(implementation, address(gauge), address(this));
        booster.addPool(rebalance, address(gauge), address(this));
        booster.deactivatePool(0);
        vm.stopPrank();
        assertEq(booster.poolManager(), address(manager));
        assertEq(pools.poolLength(), 1);
        (address impl, address pool, address token,, uint8 active) = pools.poolInfo(0);
        assertEq(impl, rebalance);
        assertEq(pool, address(gauge));
        assertEq(token, address(this));
        assertEq(active, 0);
    }

    function testOwnerCannotListRebalanceWithWrongRegistry() public {
        address wrong = address(new StakingProxyRebalancePool(USER, address(0), address(0), address(this)));
        vm.expectRevert("wrong registry");
        booster.addPool(wrong, address(gauge), address(this));
        assertEq(pools.poolLength(), 0);
    }

    function testManagerCannotListRebalanceAndShutdownBlocksOwner() public {
        address rebalance = _rebalanceImplementation();
        booster.setPoolManager(KEEPER);
        vm.prank(KEEPER);
        vm.expectRevert("!o_auth");
        booster.addPool(rebalance, address(gauge), address(this));
        booster.shutdownSystem();
        vm.expectRevert("shutdown");
        booster.addPool(rebalance, address(gauge), address(this));
        assertEq(pools.poolLength(), 0);
    }

    function testRejectInvalidImplementationAndShutdown() public {
        vm.expectRevert("invalid implementation");
        manager.setImplementation(USER);
        address wrong = address(new StakingProxyERC20(USER, fees, MINTER));
        vm.expectRevert("wrong registry");
        manager.setImplementation(wrong);
        manager.setUseOperators(false);
        booster.shutdownSystem();
        vm.expectRevert("shutdown");
        manager.addPool(0);
    }

    function testRejectBaseTemplate() public {
        address base = address(new StakingProxyBase(address(pools), fees, MINTER));
        vm.expectRevert("wrong vault version");
        manager.setImplementation(base);
    }

    function testRejectWrongFeeRegistry() public {
        address missing = address(new StakingProxyERC20(address(pools), address(0), MINTER));
        vm.expectRevert("wrong fee registry");
        manager.setImplementation(missing);
        address other = address(new StakingProxyERC20(address(pools), address(new FeeRegistry()), MINTER));
        vm.expectRevert("wrong fee registry");
        manager.setImplementation(other);
    }

    function testRejectWrongMinter() public {
        address wrong = address(new StakingProxyERC20(address(pools), fees, USER));
        vm.expectRevert("wrong minter");
        manager.setImplementation(wrong);
    }

    function testRecheckFeeRegistryAfterBoosterHandoff() public {
        manager.setUseOperators(false);
        address nextFees = address(new FeeRegistry());
        Booster next = new Booster(PROXY, address(0), address(0), address(pools), nextFees);
        next.setPoolManager(address(manager));
        vm.mockCall(PROXY, abi.encodeWithSelector(IVoterProxy.operator.selector), abi.encode(address(next)));
        vm.prank(PROXY);
        pools.setOperator(address(next));
        vm.expectRevert("wrong fee registry");
        manager.addPool(0);
        address updated = address(new StakingProxyERC20(address(pools), nextFees, MINTER));
        manager.setImplementation(updated);
        assertEq(manager.addPool(0), 0);
        (address registered,,,,) = pools.poolInfo(0);
        assertEq(registered, updated);
    }

    function testControllerMustRecognizeEnumeratedGauge() public {
        RegistrationGauge other = new RegistrationGauge(CONTROLLER, address(this));
        vm.mockCall(CONTROLLER, abi.encodeWithSelector(IGaugeController.gauges.selector, 1), abi.encode(address(other)));
        vm.mockCallRevert(
            CONTROLLER,
            abi.encodeWithSelector(IGaugeController.gauge_types.selector, address(other)),
            abi.encodeWithSignature("Error(string)", "unregistered")
        );
        manager.setUseOperators(false);
        vm.expectRevert("unregistered");
        manager.addPool(1);
        assertEq(pools.poolLength(), 0);
    }

    function testManagerFollowsNewBoosterAndRechecksImplementationRegistry() public {
        manager.setUseOperators(false);
        PoolRegistry replacement = new PoolRegistry();
        Booster next = new Booster(PROXY, address(0), address(0), address(replacement), fees);
        next.setPoolManager(address(manager));
        vm.mockCall(PROXY, abi.encodeWithSelector(IVoterProxy.operator.selector), abi.encode(address(next)));
        vm.expectRevert("wrong registry");
        manager.addPool(0);
        assertEq(pools.poolLength(), 0);
        assertEq(replacement.poolLength(), 0);
        address otherImpl = address(new StakingProxyERC20(address(replacement), fees, MINTER));
        vm.expectRevert("wrong registry");
        manager.setImplementation(otherImpl);
    }

    function testFuzzRejectOutOfRangeIndex(uint256 index) public {
        vm.assume(index >= 2);
        manager.setUseOperators(false);
        vm.expectRevert("invalid index");
        manager.addPool(index);
    }

    function testRejectMissingGaugeWrongControllerInactiveAndBadStake() public {
        manager.setUseOperators(false);
        _list(1, address(0), 0);
        vm.expectRevert("invalid gauge");
        manager.addPool(1);
        _list(1, address(new RegistrationGauge(USER, address(this))), 0);
        vm.expectRevert("wrong controller");
        manager.addPool(1);
        _list(1, address(new RegistrationGauge(CONTROLLER, USER)), 0);
        vm.expectRevert("invalid token");
        manager.addPool(1);
        gauge.setVoteOwner(USER);
        vm.expectRevert("cannot share");
        manager.addPool(0);
        gauge.disable();
        vm.expectRevert("inactive");
        manager.addPool(0);
        assertEq(pools.poolLength(), 0);
    }

    function testDeactivationRequiresCurrentOwnerOrPoolManager() public {
        manager.setOperator(KEEPER, true);
        vm.prank(KEEPER);
        uint256 pid = manager.addPool(0);
        booster.setPendingOwner(USER);
        vm.prank(USER);
        vm.expectRevert("!pool_auth");
        booster.deactivatePool(pid);
        vm.prank(KEEPER);
        vm.expectRevert("!pool_auth");
        booster.deactivatePool(pid);

        vm.prank(USER);
        booster.acceptPendingOwner();
        vm.expectRevert("!pool_auth");
        booster.deactivatePool(pid);
        vm.prank(USER);
        booster.deactivatePool(pid);
        assertEq(booster.poolManager(), address(manager));

        vm.prank(KEEPER);
        uint256 replacement = manager.addPool(0);
        vm.prank(USER);
        booster.setPoolManager(KEEPER);
        vm.prank(KEEPER);
        booster.deactivatePool(replacement);
        (,,,, uint8 active) = pools.poolInfo(replacement);
        assertEq(active, 0);
    }

    function testOwnerAndPoolManagerCanBothSetRewardDefaults() public {
        address original = pools.rewardImplementation();
        address next = address(new MultiRewards(address(pools)));
        booster.setPoolRewardImplementation(next);
        booster.setRewardActiveOnCreation(true);
        assertEq(pools.rewardImplementation(), next);
        assertTrue(pools.rewardsStartActive());
        assertEq(booster.poolManager(), address(manager));

        booster.setPoolManager(USER);
        vm.startPrank(USER);
        booster.setPoolRewardImplementation(original);
        booster.setRewardActiveOnCreation(false);
        vm.stopPrank();
        assertEq(pools.rewardImplementation(), original);
        assertFalse(pools.rewardsStartActive());
    }

    function testListingOperatorAndVotingDelegateCannotSetRewardDefaults() public {
        manager.setOperator(KEEPER, true);
        booster.setVotingDelegate(USER);
        vm.prank(KEEPER);
        vm.expectRevert("!pool_auth");
        booster.setPoolRewardImplementation(implementation);
        vm.prank(USER);
        vm.expectRevert("!pool_auth");
        booster.setRewardActiveOnCreation(true);
    }

    function testUnsetPoolManagerLeavesOwnerInControl() public {
        booster.setPoolManager(address(0));
        vm.prank(address(0));
        vm.expectRevert("!pool_auth");
        booster.setRewardActiveOnCreation(true);
        booster.setRewardActiveOnCreation(true);
        assertTrue(pools.rewardsStartActive());
    }

    function testPermissionlessReplacementRequiresDeadPoolNotDeadGauge() public {
        _list(1, address(gauge), 0);
        manager.setUseOperators(false);
        vm.prank(USER);
        assertEq(manager.addPool(0), 0);
        vm.prank(KEEPER);
        vm.expectRevert("duplicate gauge");
        manager.addPool(1);

        booster.deactivatePool(0);
        address next = address(new StakingProxyERC20(address(pools), fees, MINTER));
        manager.setImplementation(next);
        vm.prank(KEEPER);
        assertEq(manager.addPool(1), 1);
        assertEq(manager.gaugeMap(address(gauge)), 2);
        (address original,,,, uint8 oldActive) = pools.poolInfo(0);
        assertEq(original, implementation);
        assertEq(oldActive, 0);
        (address replacement, address target,,, uint8 active) = pools.poolInfo(1);
        assertEq(replacement, next);
        assertEq(target, address(gauge));
        assertEq(active, 1);
        vm.prank(USER);
        vm.expectRevert("duplicate gauge");
        manager.addPool(0);
        booster.deactivatePool(1);
        gauge.disable();
        vm.expectRevert("inactive");
        manager.addPool(0);
        assertEq(pools.poolLength(), 2);
    }

    function testConstructorIndexesPidZeroAndChecksLiveStatus() public {
        manager.setUseOperators(false);
        manager.addPool(0);
        // An unrelated row must not be consulted to check or replace PID zero.
        _list(1, address(new RegistrationGauge(CONTROLLER, address(this))), 0);
        manager.addPool(1);
        manager = new PoolManager(new address[](0));
        booster.setPoolManager(address(manager));
        manager.setImplementation(implementation);
        manager.setUseOperators(false);
        assertEq(manager.gaugeMap(address(gauge)), 1);
        assertEq(manager.gaugeMap(USER), 0);
        vm.mockCallRevert(address(pools), abi.encodeWithSignature("poolInfo(uint256)", 1), abi.encode("scanned"));
        vm.expectRevert("duplicate gauge");
        manager.addPool(0);
        booster.deactivatePool(0);
        assertEq(manager.addPool(0), 2);
        assertEq(manager.gaugeMap(address(gauge)), 3);
    }

    function testKilledDuplicateCannotHideOlderActivePool() public {
        booster.setPoolManager(address(this));
        booster.addPool(implementation, address(gauge), address(this));
        booster.addPool(implementation, address(gauge), address(this));
        manager = new PoolManager(new address[](0));
        booster.setPoolManager(address(manager));
        manager.setImplementation(implementation);
        manager.setUseOperators(false);
        booster.deactivatePool(1);
        vm.expectRevert("duplicate gauge");
        manager.addPool(0);
        booster.deactivatePool(0);
        assertEq(manager.addPool(0), 2);
        assertEq(manager.gaugeMap(address(gauge)), 3);
    }

    function testLateRegistrationCannotBypassDuplicateCheck() public {
        // Another manager may still be listing pools between staging and handoff.
        booster.setPoolManager(address(this));
        booster.addPool(implementation, address(gauge), address(this));
        booster.setPoolManager(address(manager));
        manager.setUseOperators(false);
        vm.expectRevert("duplicate gauge");
        manager.addPool(0);
        booster.deactivatePool(0);
        assertEq(manager.addPool(0), 1);
    }

    function testUnrelatedGaugeWithSameTokenDoesNotReadEarlierPool() public {
        manager.setUseOperators(false);
        manager.addPool(0);
        RegistrationGauge other = new RegistrationGauge(CONTROLLER, address(this));
        _list(1, address(other), 0);
        vm.mockCallRevert(address(pools), abi.encodeWithSignature("poolInfo(uint256)", 0), abi.encode("scanned"));
        assertEq(manager.addPool(1), 1);
    }
}
