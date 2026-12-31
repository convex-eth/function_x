// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {PoolManager} from "../src/boosting/PoolManager.sol";
import {PoolRegistry} from "../src/boosting/PoolRegistry.sol";
import {MultiRewards} from "../src/boosting/MultiRewards.sol";
import {StakingProxyERC20} from "../src/boosting/StakingProxyERC20.sol";
import {StakingProxyRebalancePool} from "../src/boosting/StakingProxyRebalancePool.sol";
import {IFxnGauge} from "../src/interfaces/IFxnGauge.sol";
import {IBoosterOwner} from "./DeployReplacement.t.sol";

interface IStableSwapNG {
    function coins(uint256 i) external view returns (address);
    function add_liquidity(uint256[] calldata amounts, uint256 minMint) external returns (uint256);
}

contract PoolManagerForkTest is Test {
    FxnVoterProxy constant PROXY = FxnVoterProxy(0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881);
    address constant MINTER = 0xC8b194925D55d5dE9555AD1db74c149329F71DeF;
    IFxnGauge constant GAUGE = IFxnGauge(0xA3c0f7360b922136cc8B89063BE1e8daF70427bD);
    IERC20 constant LP = IERC20(0x851907CAC684797eee43669798D78004e269Cb5E);
    address constant KEEPER = address(0xBEEF);
    PoolManager manager;
    Booster booster;
    PoolRegistry pools;
    address implementation;

    function _fork() internal {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0);
        vm.createSelectFork(rpc, 26_740_309);
        vm.setEvmVersion("cancun");
        booster = Booster(PROXY.operator());
        pools = PoolRegistry(booster.poolRegistry());
        implementation = address(new StakingProxyERC20(address(pools), booster.feeRegistry(), MINTER));
        manager = new PoolManager(new address[](0));
        IBoosterOwner core = IBoosterOwner(booster.owner());
        vm.startPrank(PROXY.owner());
        core.execute(address(manager), abi.encodeWithSelector(PoolManager.setImplementation.selector, implementation));
        core.execute(address(manager), abi.encodeWithSelector(PoolManager.setOperator.selector, KEEPER, true));
        core.execute(address(booster), abi.encodeWithSelector(Booster.setPoolManager.selector, address(manager)));
        vm.stopPrank();
        assertEq(pools.operator(), address(booster));
        assertEq(booster.poolManager(), address(manager));
    }

    function testLiveBoosterAddsGaugeAndUserCanStakeAndExit() public {
        _fork();
        uint256 count = pools.poolLength();
        vm.prank(KEEPER);
        uint256 pid = manager.addPool(38); // FX controller index, NOT Convex pid 38
        assertEq(pid, count);
        assertEq(pools.poolLength(), count + 1);
        (address impl, address gauge, address token, address rewards, uint8 active) = pools.poolInfo(pid);
        assertEq(impl, implementation);
        assertEq(gauge, address(GAUGE));
        assertEq(token, address(LP));
        assertEq(active, 1);
        assertEq(MultiRewards(rewards).poolId(), pid);
        vm.prank(KEEPER);
        vm.expectRevert("duplicate gauge");
        manager.addPool(38);

        StakingProxyERC20 vault = StakingProxyERC20(booster.createVault(pid));
        assertEq(pools.vaultMap(pid, address(this)), address(vault));
        assertEq(vault.owner(), address(this));
        assertEq(vault.gaugeAddress(), gauge);
        assertEq(vault.stakingToken(), token);
        assertEq(vault.rewards(), rewards);
        assertEq(GAUGE.getStakerVoteOwner(address(vault)), address(PROXY));
        assertEq(GAUGE.rewardReceiver(address(vault)), address(this));
        _stakeAndExit(vault);
    }

    function _stakeAndExit(StakingProxyERC20 vault) internal {
        // Fund the user in frxUSD; mint real LP shares and exercise both vault and gauge.
        IStableSwapNG pool = IStableSwapNG(address(LP));
        IERC20 frxUSD = IERC20(pool.coins(1));
        uint256[] memory amounts = new uint256[](2);
        amounts[1] = 1 ether;
        deal(address(frxUSD), address(this), amounts[1]);
        frxUSD.approve(address(pool), amounts[1]);
        uint256 amount = pool.add_liquidity(amounts, 0.98 ether);
        assertEq(LP.balanceOf(address(this)), amount);
        LP.approve(address(vault), amount);
        vault.deposit(amount);
        assertEq(GAUGE.balanceOf(address(vault)), amount);
        assertEq(LP.balanceOf(address(this)), 0);
        vault.withdraw(amount);
        assertEq(GAUGE.balanceOf(address(vault)), 0);
        assertEq(LP.balanceOf(address(this)), amount);
    }

    function testOwnerAddsRebalancePoolWithoutChangingManager() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0);
        // One block before the first btcUSD pool was listed. Use the historical governance accounts.
        vm.createSelectFork(rpc, 19_732_410);
        vm.setEvmVersion("cancun");
        Booster old = Booster(PROXY.operator());
        pools = PoolRegistry(old.poolRegistry());
        booster = new Booster(address(PROXY), old.fxnDepositor(), old.cvxfxn(), address(pools), old.feeRegistry());
        manager = new PoolManager(new address[](0));
        booster.setPoolManager(address(manager));
        address governance = old.owner();
        booster.setPendingOwner(governance);
        vm.startPrank(governance);
        booster.acceptPendingOwner();
        old.shutdownSystem();
        vm.stopPrank();
        vm.prank(PROXY.owner());
        PROXY.setOperator(address(booster));
        vm.prank(governance);
        booster.claimOperatorRoles();

        IFxnGauge pool = IFxnGauge(0xf291EC9C2F87A41386fd94eC4BCdC3270eD04482);
        address btcUSD = 0x9D11ab23d33aD026C466CE3c124928fDb69Ba20E;
        implementation = address(new StakingProxyRebalancePool(address(pools), old.feeRegistry(), MINTER, btcUSD));
        address token = pool.asset();
        uint256 pid = pools.poolLength();
        assertEq(pid, 25);
        vm.prank(governance);
        booster.addPool(implementation, address(pool), token);
        assertEq(booster.poolManager(), address(manager));
        assertEq(pools.operator(), address(booster));
        assertEq(pools.poolLength(), pid + 1);

        StakingProxyRebalancePool vault = StakingProxyRebalancePool(booster.createVault(pid));
        assertEq(vault.vaultVersion(), 3);
        assertEq(vault.gaugeAddress(), address(pool));
        assertEq(vault.stakingToken(), token);
        assertEq(vault.fxusd(), btcUSD);
        assertEq(pool.getStakerVoteOwner(address(vault)), address(PROXY));
        _stakeBaseAndExit(pool, vault);
    }

    function _stakeBaseAndExit(IFxnGauge pool, StakingProxyRebalancePool vault) internal {
        IERC20 wbtc = IERC20(pool.baseToken());
        uint256 amount = 1_000_000; // 0.01 WBTC
        deal(address(wbtc), address(this), amount);
        wbtc.approve(address(vault), amount);
        vault.depositBase(amount, 500 ether);
        uint256 shares = pool.balanceOf(address(vault));
        assertGe(shares, 500 ether);
        assertEq(wbtc.balanceOf(address(this)), 0);
        vault.withdrawAsBase(shares, 990_000);
        assertEq(pool.balanceOf(address(vault)), 0);
        assertGe(wbtc.balanceOf(address(this)), 990_000);
    }

    function testReplaceSeededPoolAfterDeactivationAndKeepOldVault() public {
        _fork();
        uint256 count = pools.poolLength();
        (, address gauge, address token,, uint8 active) = pools.poolInfo(32);
        assertEq(active, 1);
        assertEq(manager.gaugeMap(gauge), 33);
        address original = booster.createVault(32);
        IBoosterOwner core = IBoosterOwner(booster.owner());
        vm.startPrank(PROXY.owner());
        core.execute(address(booster), abi.encodeWithSelector(Booster.setPoolManager.selector, address(core)));
        core.execute(address(booster), abi.encodeWithSelector(Booster.deactivatePool.selector, 32));
        core.execute(address(booster), abi.encodeWithSelector(Booster.setPoolManager.selector, address(manager)));
        core.execute(address(manager), abi.encodeWithSelector(PoolManager.setUseOperators.selector, false));
        vm.stopPrank();
        uint256 pid = manager.addPool(24);
        assertEq(pid, count);
        assertEq(manager.gaugeMap(gauge), pid + 1);
        assertEq(pools.vaultMap(32, address(this)), original);
        StakingProxyERC20 vault = StakingProxyERC20(booster.createVault(pid));
        assertNotEq(address(vault), original);
        assertEq(vault.gaugeAddress(), gauge);
        assertEq(vault.stakingToken(), token);
        assertEq(IFxnGauge(gauge).getStakerVoteOwner(address(vault)), address(PROXY));
        vm.prank(KEEPER);
        vm.expectRevert("duplicate gauge");
        manager.addPool(24);
        assertEq(pools.poolLength(), count + 1);
    }

    function testExistingInactiveUnsupportedAndOutOfRangeRevert() public {
        _fork();
        uint256 count = pools.poolLength();
        vm.startPrank(KEEPER);
        vm.expectRevert("duplicate gauge");
        manager.addPool(24); // existing pid 32
        vm.expectRevert("inactive");
        manager.addPool(10);
        vm.expectRevert("unsupported type");
        manager.addPool(5); // Rebalance Pool
        vm.expectRevert("unsupported type");
        manager.addPool(3); // Fundraising
        vm.expectRevert("invalid index");
        manager.addPool(44);
        vm.stopPrank();
        assertEq(pools.poolLength(), count);
    }
}
