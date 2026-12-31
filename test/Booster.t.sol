// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";

contract FeeToken is ERC20 {
    constructor() ERC20("Fee token", "FEE") {
        _mint(msg.sender, type(uint256).max);
    }
}

contract FeeDistributor {
    ERC20 immutable token;

    constructor(ERC20 _token) {
        token = _token;
    }

    function claim() external {
        claim(msg.sender);
    }

    function claim(address account) public {
        uint256 amount = token.balanceOf(address(this));
        if (amount != 0) require(token.transfer(account, amount));
    }
}

contract FeeQueue {
    ERC20 immutable token;
    uint256 public processed;
    uint256 public calls;

    constructor(ERC20 _token) {
        token = _token;
    }

    function processFees() external {
        processed = token.balanceOf(address(this));
        ++calls;
    }
}

contract BoosterTest is Test {
    FxnVoterProxy proxy;
    Booster booster;
    FeeToken token;
    FeeDistributor distributor;
    FeeQueue queue;
    address constant KEEPER = address(0xBEEF);

    function setUp() public {
        token = new FeeToken();
        // The real proxy constructor approves the mainnet FXN token. Supply ERC20 code locally.
        vm.etch(0x365AccFCa291e7D3914637ABf1F7635dB165Bb09, address(token).code);
        proxy = new FxnVoterProxy();
        booster = new Booster(address(proxy), address(0), address(0), address(0), address(0));
        proxy.setOperator(address(booster));
        distributor = new FeeDistributor(token);
        queue = new FeeQueue(token);
        booster.setFeeToken(address(token), address(distributor));
        booster.setFeeQueue(address(queue));
    }

    function testSweepAfterThirdPartyClaim() public {
        assertTrue(token.transfer(address(distributor), 7 ether));
        vm.prank(address(0xCAFE));
        distributor.claim(address(proxy));
        assertEq(token.balanceOf(address(proxy)), 7 ether);

        vm.prank(KEEPER);
        booster.claimFees();
        assertEq(token.balanceOf(address(proxy)), 0);
        assertEq(token.balanceOf(address(queue)), 7 ether);
        assertEq(queue.processed(), 7 ether);
        assertEq(queue.calls(), 1);
        assertEq(token.balanceOf(KEEPER), 0);
    }

    function testFuzzSweepExistingAndNewFees(uint128 existing, uint128 fresh) public {
        assertTrue(token.transfer(address(proxy), existing));
        assertTrue(token.transfer(address(distributor), fresh));
        assertTrue(token.transfer(address(booster), 1));
        booster.claimFees();
        assertEq(token.balanceOf(address(proxy)), 0);
        assertEq(token.balanceOf(address(distributor)), 0);
        assertEq(token.balanceOf(address(booster)), 1);
        assertEq(token.balanceOf(address(queue)), uint256(existing) + fresh);
        assertEq(queue.processed(), uint256(existing) + fresh);
    }

    function testEmptyClaimStillProcessesQueueWithoutZeroTransfer() public {
        assertTrue(token.transfer(address(queue), 5));
        vm.mockCallRevert(address(token), abi.encodeWithSelector(token.transfer.selector, address(queue), 0), "zero");
        booster.claimFees();
        assertEq(queue.processed(), 5);
        assertEq(queue.calls(), 1);
    }

    function testMissingQueueReverts() public {
        booster.setFeeQueue(address(0));
        vm.expectRevert("!queue");
        booster.claimFees();
    }

    function testDistributorWithoutCodeCannotSilentlySucceed() public {
        booster.setFeeToken(address(token), address(0xDEAD));
        vm.expectRevert("!distro");
        booster.claimFees();
        assertEq(queue.calls(), 0);
    }

    function testQueueFailureRollsBackBothTransfers() public {
        assertTrue(token.transfer(address(proxy), 7));
        assertTrue(token.transfer(address(distributor), 5));
        vm.mockCallRevert(address(queue), abi.encodeWithSelector(queue.processFees.selector), "queue failed");
        vm.expectRevert("queue failed");
        booster.claimFees();
        assertEq(token.balanceOf(address(proxy)), 7);
        assertEq(token.balanceOf(address(distributor)), 5);
        assertEq(token.balanceOf(address(queue)), 0);
    }

    function testClaimFailureDoesNotProcessFees() public {
        vm.mockCallRevert(address(distributor), abi.encodeWithSignature("claim()"), "failure");
        vm.expectRevert("Proxy Call Fail");
        booster.claimFees();
        assertEq(queue.calls(), 0);
    }

    function testFalseTransferRollsBackClaim() public {
        assertTrue(token.transfer(address(distributor), 10));
        vm.mockCall(
            address(token), abi.encodeWithSelector(token.transfer.selector, address(queue), 10), abi.encode(false)
        );
        vm.expectRevert("Fee transfer failed");
        booster.claimFees();
        assertEq(token.balanceOf(address(distributor)), 10);
        assertEq(token.balanceOf(address(proxy)), 0);
        assertEq(queue.calls(), 0);
    }
}
