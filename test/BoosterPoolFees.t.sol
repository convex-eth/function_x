// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {Booster} from "../src/Booster.sol";
import {FeeRegistry} from "../src/boosting/FeeRegistry.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {IBooster} from "../src/interfaces/IBooster.sol";

contract BoosterPoolFeesForkTest is Test {
    FxnVoterProxy constant PROXY = FxnVoterProxy(0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881);
    FeeRegistry fees;
    Booster next;

    function setUp() public {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0);
        vm.createSelectFork(rpc, 26_740_309);
        vm.setEvmVersion("cancun");
        Booster old = Booster(PROXY.operator());
        fees = FeeRegistry(old.feeRegistry());
        assertEq(fees.owner(), address(PROXY));
        assertEq(fees.totalFees(), 1700);
        vm.prank(old.owner());
        vm.expectRevert("Proxy Call Fail");
        IPastBooster(address(old)).setPoolFees(850, 0, 850);
        next = new Booster(address(PROXY), old.fxnDepositor(), old.cvxfxn(), old.poolRegistry(), address(fees));
        vm.prank(old.owner());
        old.shutdownSystem();
        vm.prank(PROXY.owner());
        PROXY.setOperator(address(next));
    }

    function testRegistryUsesOneTotalRateAndEnforcesItsCap() public {
        IBooster setter = IBooster(address(next));
        address deposit = fees.feeDeposit();
        setter.setPoolFees(0);
        assertEq(fees.totalFees(), 0);
        uint256 cap = fees.maxFees();
        setter.setPoolFees(cap);
        assertEq(fees.totalFees(), cap);
        vm.expectRevert("Proxy Call Fail");
        setter.setPoolFees(cap + 1);
        assertEq(fees.totalFees(), cap);
        assertEq(fees.feeDeposit(), deposit);
    }

    function testDelegateAndShutdownCannotChangeFees() public {
        address delegate = address(0xBEEF);
        next.setVotingDelegate(delegate);
        vm.prank(delegate);
        vm.expectRevert("!o_auth");
        IBooster(address(next)).setPoolFees(0);
        next.shutdownSystem();
        vm.expectRevert("shutdown");
        IBooster(address(next)).setPoolFees(0);
        assertEq(fees.totalFees(), 1700);
    }
}

interface IPastBooster {
    function setPoolFees(uint256, uint256, uint256) external;
}
