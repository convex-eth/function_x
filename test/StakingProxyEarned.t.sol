// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Booster} from "../src/Booster.sol";
import {PoolRegistry} from "../src/boosting/PoolRegistry.sol";
import {StakingProxyERC20} from "../src/boosting/StakingProxyERC20.sol";
import {StakingProxyRebalancePool} from "../src/boosting/StakingProxyRebalancePool.sol";
import {IFeeRegistry} from "../src/interfaces/IFeeRegistry.sol";
import {IFxnGauge} from "../src/interfaces/IFxnGauge.sol";
import {IFxnTokenMinter} from "../src/interfaces/IFxnTokenMinter.sol";
import {IProxyVault} from "../src/interfaces/IProxyVault.sol";
import {IConvexVault} from "../src/interfaces/IConvexVault.sol";

contract StakingProxyEarnedForkTest is Test {
    PoolRegistry constant POOLS = PoolRegistry(0xdB95d646012bB87aC2E6CD63eAb2C42323c1F5AF);
    IFeeRegistry constant FEES = IFeeRegistry(0x4f258feCc91b2ff162cA702c2Bd9ABf2AF089611);
    address constant MINTER = 0xC8b194925D55d5dE9555AD1db74c149329F71DeF;
    IERC20 constant FXN = IERC20(0x365AccFCa291e7D3914637ABf1F7635dB165Bb09);
    address constant OWNER = address(0xA11CE);
    address constant CALLER = address(0xBEEF);

    function _fork(uint256 blockNumber) internal {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0);
        vm.createSelectFork(rpc, blockNumber);
        // The live staking tokens use newer opcodes than our London compiler target.
        vm.setEvmVersion("cancun");
    }

    function _stake(uint256 pid, address implementation) internal returns (IProxyVault vault) {
        (, address gauge, address token,,) = POOLS.poolInfo(pid);
        Booster booster = Booster(POOLS.operator());
        uint256 newPid = POOLS.poolLength();
        vm.prank(booster.poolManager());
        booster.addPool(implementation, gauge, token);

        // Only fund the depositor. All rewards accrue through the live gauge and minter.
        deal(token, OWNER, 100 ether);
        vm.startPrank(OWNER);
        vault = IProxyVault(booster.createVault(newPid));
        IERC20(token).approve(address(vault), 100 ether);
        IConvexVault(address(vault)).deposit(100 ether);
        vm.stopPrank();
        assertGt(IFxnGauge(gauge).balanceOf(address(vault)), 0);
        vm.warp(block.timestamp + 1 hours);
    }

    function _checkEarned(IProxyVault vault, IERC20 extra, uint256 index) internal {
        uint256 beforeExtra = extra.balanceOf(OWNER);
        uint256 beforeFxn = FXN.balanceOf(OWNER);
        address deposit = FEES.getFeeDepositor(address(0));
        uint256 beforeFees = FXN.balanceOf(deposit);
        vm.prank(CALLER);
        (address[] memory tokens, uint256[] memory amounts) = vault.earned();
        assertEq(tokens[index], address(extra));
        assertGt(amounts[index], 0);
        assertEq(extra.balanceOf(OWNER) - beforeExtra, amounts[index], "owner did not receive extra");
        assertEq(extra.balanceOf(address(vault)), 0);
        assertEq(extra.balanceOf(CALLER), 0);
        uint256 gross = FXN.balanceOf(address(vault));
        assertGt(gross, 0);
        assertEq(FXN.balanceOf(OWNER), beforeFxn);
        assertEq(FXN.balanceOf(deposit), beforeFees);

        vm.prank(CALLER);
        (, uint256[] memory again) = vault.earned();
        assertEq(again[index], 0);
        uint256 fee = gross * FEES.totalFees() / 10_000;
        vm.prank(CALLER);
        vault.getReward(false);
        assertEq(extra.balanceOf(OWNER) - beforeExtra, amounts[index]);
        assertEq(FXN.balanceOf(address(vault)), 0);
        assertEq(FXN.balanceOf(OWNER) - beforeFxn, gross - fee);
        assertEq(_fxnTotal(tokens, amounts), gross - fee, "single FXN quote");
        assertEq(FXN.balanceOf(deposit) - beforeFees, fee);
    }

    function _fxnTotal(address[] memory tokens, uint256[] memory amounts) internal pure returns (uint256 total) {
        for (uint256 i; i < tokens.length; ++i) {
            if (tokens[i] == address(FXN)) total += amounts[i];
        }
    }

    function _erc20(uint256 blockNumber) internal returns (IProxyVault vault) {
        _fork(blockNumber);
        vault = _stake(32, address(new StakingProxyERC20(address(POOLS), address(FEES), MINTER)));
        assertEq(vault.vaultVersion(), 2);
    }

    struct FxnClaim {
        uint256 paid;
        uint256 fee;
        uint256 minted;
    }

    function _claimFxn(IProxyVault vault) internal returns (FxnClaim memory result) {
        address queue = FEES.getFeeDepositor(vault.usingProxy());
        address gauge = vault.gaugeAddress();
        uint256 beforeFees = FXN.balanceOf(queue);
        uint256 beforeOwner = FXN.balanceOf(OWNER);
        uint256 beforeMint = IFxnTokenMinter(MINTER).minted(address(vault), gauge);
        vm.prank(CALLER);
        vault.getReward();
        result.paid = FXN.balanceOf(OWNER) - beforeOwner;
        result.fee = FXN.balanceOf(queue) - beforeFees;
        result.minted = IFxnTokenMinter(MINTER).minted(address(vault), gauge) - beforeMint;
        assertEq(FXN.balanceOf(address(vault)), 0);
    }

    function _checkPreview(IProxyVault vault, FxnClaim memory direct, uint256 gaugeFxn) internal {
        IFxnGauge gauge = IFxnGauge(vault.gaugeAddress());
        uint256 held = FXN.balanceOf(address(vault));
        uint256 issued = IFxnTokenMinter(MINTER).minted(address(vault), address(gauge));
        uint256 ownerBalance = FXN.balanceOf(OWNER);
        address queue = FEES.getFeeDepositor(vault.usingProxy());
        uint256 fees = FXN.balanceOf(queue);
        vm.prank(CALLER);
        (address[] memory tokens, uint256[] memory amounts) = vault.earned();
        assertEq(tokens[0], address(FXN));
        assertEq(tokens[4], address(FXN));
        assertEq(amounts[0], held + direct.minted - direct.fee, "net primary");
        assertEq(amounts[4], gaugeFxn, "gauge FXN");
        assertEq(_fxnTotal(tokens, amounts), direct.paid);
        assertEq(IFxnTokenMinter(MINTER).minted(address(vault), address(gauge)), issued, "preview minted");
        assertEq(FXN.balanceOf(address(vault)), held, "preview moved FXN");
        assertEq(FXN.balanceOf(OWNER), ownerBalance);
        assertEq(FXN.balanceOf(queue), fees);
        assertEq(FXN.balanceOf(CALLER), 0);
    }

    function _checkFxn(IProxyVault vault, bool hasGaugeFxn, uint256 previews) internal {
        IFxnGauge gauge = IFxnGauge(vault.gaugeAddress());
        uint256 position = gauge.balanceOf(address(vault));
        // The control claim must start before any checkpoints from earned().
        uint256 snap = vm.snapshotState();
        FxnClaim memory direct = _claimFxn(vault);
        assertTrue(vm.revertToState(snap));
        assertGt(direct.minted, 0);
        uint256 gross = FXN.balanceOf(address(vault)) + direct.minted;
        assertGt(direct.fee, 0);
        assertEq(direct.fee, gross * FEES.totalFees() / 10_000);
        uint256 gaugeFxn = direct.paid + direct.fee - gross;
        if (hasGaugeFxn) assertGt(gaugeFxn, 0);
        else assertEq(gaugeFxn, 0);

        for (uint256 i; i < previews; ++i) {
            _checkPreview(vault, direct, gaugeFxn);
            assertEq(gauge.balanceOf(address(vault)), position);
        }

        FxnClaim memory afterPreview = _claimFxn(vault);
        assertEq(afterPreview.paid, direct.paid, "owner payout changed");
        assertEq(afterPreview.fee, direct.fee, "fee changed");
        assertEq(afterPreview.minted, direct.minted);
        assertEq(gauge.balanceOf(address(vault)), position);
        (address[] memory settledTokens, uint256[] memory settledAmounts) = vault.earned();
        assertEq(_fxnTotal(settledTokens, settledAmounts), 0);
    }

    function testERC20MintedAndGaugeFxnMatchIndependentClaim() public {
        _checkFxn(_erc20(25_880_000), true, 1);
    }

    function testERC20RepeatedPreviewsAfterPriorClaimWithHeldFxn() public {
        IProxyVault vault = _erc20(25_880_000);
        assertGt(_claimFxn(vault).minted, 101);
        // Held dust and new issuance must be combined before rounding the fee.
        vm.prank(OWNER);
        FXN.transfer(address(vault), 101);
        vm.warp(block.timestamp + 1 hours);
        _checkFxn(vault, true, 2);
    }

    function testERC20EarnedAfterFullExit() public {
        IProxyVault vault = _erc20(25_880_000);
        IFxnGauge gauge = IFxnGauge(vault.gaugeAddress());
        uint256 amount = gauge.balanceOf(address(vault));
        vm.prank(OWNER);
        IConvexVault(address(vault)).withdraw(amount);
        assertEq(gauge.balanceOf(address(vault)), 0);
        _checkFxn(vault, true, 2);
    }

    function testERC20NoNewGaugeFxnDoesNotReportTheFeeAsAnExtra() public {
        // FXN is still listed but the gauge distribution has ended.
        _checkFxn(_erc20(26_740_309), false, 2);
    }

    function testERC20EarnedQuotesCrvWithoutCollectingOrSweepingIt() public {
        IProxyVault vault = _erc20(20_800_000);
        IERC20 crv = IERC20(0xD533a949740bb3306d119CC777fa900bA034cd52);
        vault.getReward();
        uint256 held = crv.balanceOf(OWNER);
        assertGt(held, 0);
        vm.prank(OWNER);
        crv.transfer(address(vault), held);
        vm.warp(block.timestamp + 1 hours);

        vm.prank(CALLER);
        (address[] memory tokens, uint256[] memory amounts) = vault.earned();
        assertEq(tokens[1], address(crv));
        assertGt(amounts[1], 0);
        vm.prank(CALLER);
        (, uint256[] memory again) = vault.earned();
        assertEq(again[1], amounts[1]);
        assertEq(crv.balanceOf(address(vault)), held);
        assertEq(crv.balanceOf(OWNER), 0);
        assertEq(crv.balanceOf(CALLER), 0);

        vm.prank(CALLER);
        vault.getReward();
        assertEq(crv.balanceOf(OWNER), amounts[1]);
        assertEq(crv.balanceOf(address(vault)), held);
        address[] memory recover = new address[](1);
        recover[0] = address(crv);
        vm.prank(OWNER);
        IConvexVault(address(vault)).transferTokens(recover);
        assertEq(crv.balanceOf(OWNER), held + amounts[1]);
        assertEq(crv.balanceOf(address(vault)), 0);
    }

    function testRebalanceEarnedForwardsWstEthButKeepsGaugeFxn() public {
        _fork(20_800_000);
        address fxUsd = 0x085780639CC2cACd35E474e71f4d000e2405d8f6;
        address implementation = address(new StakingProxyRebalancePool(address(POOLS), address(FEES), MINTER, fxUsd));
        _checkEarned(_stake(2, implementation), IERC20(0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0), 0);
    }
}
