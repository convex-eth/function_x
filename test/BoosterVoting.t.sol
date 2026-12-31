// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {IBooster} from "../src/interfaces/IBooster.sol";

contract BoosterVotingTest is Test {
    address constant VOTER = address(0xA11CE);
    address constant OTHER = address(0xB0B);
    bytes32 constant SPACE = "fxn.eth";
    Booster booster;
    IBooster voting;
    FxnVoterProxy proxy;
    address[] gauges = [address(1), address(2)];
    uint256[] weights = [uint256(4000), uint256(6000)];
    mapping(address => uint256) votes;
    mapping(bytes32 => address) delegates;

    event VotingDelegateChanged(address indexed voter);

    function setUp() public {
        // Local ERC20 code for the proxy constructor's FXN approval.
        vm.etch(0x365AccFCa291e7D3914637ABf1F7635dB165Bb09, address(new ERC20("FXN", "FXN")).code);
        proxy = new FxnVoterProxy();
        booster = new Booster(address(proxy), address(0), address(0), address(0), address(0));
        proxy.setOperator(address(booster));
        voting = IBooster(address(booster));
    }

    // Stand in for the gauge controller and Snapshot registry, checking the actual caller.
    function vote_for_gauge_weights(address gauge, uint256 weight) external {
        require(msg.sender == address(proxy), "not proxy");
        votes[gauge] = weight;
    }

    function setDelegate(bytes32 space, address delegate) external {
        require(msg.sender == address(proxy), "not proxy");
        delegates[space] = delegate;
    }

    function _canVote(address account) internal {
        vm.startPrank(account);
        voting.voteGaugeWeight(address(this), gauges, weights);
        voting.setDelegate(address(this), account, SPACE);
        vm.stopPrank();
        assertEq(votes[gauges[0]], weights[0]);
        assertEq(votes[gauges[1]], weights[1]);
        assertEq(delegates[SPACE], account);
        (weights[0], weights[1]) = (weights[1], weights[0]);
    }

    function _cannotVote(address account) internal {
        vm.startPrank(account);
        vm.expectRevert("!v_auth");
        voting.voteGaugeWeight(address(this), gauges, weights);
        vm.expectRevert("!v_auth");
        voting.setDelegate(address(this), account, SPACE);
        vm.stopPrank();
    }

    function testOwnerAndDelegateCanBothVote() public {
        assertEq(voting.votingDelegate(), address(0));
        _canVote(address(this));
        _cannotVote(VOTER);
        vm.expectEmit(true, false, false, true, address(booster));
        emit VotingDelegateChanged(VOTER);
        voting.setVotingDelegate(VOTER);
        _canVote(VOTER);
        _canVote(address(this));
        _cannotVote(OTHER);
        assertEq(voting.votingDelegate(), VOTER);
    }

    function testRejectSurplusVotingWeights() public {
        weights.push(1);
        vm.expectRevert("length mismatch");
        voting.voteGaugeWeight(address(this), gauges, weights);
    }

    function testRejectMissingVotingWeights() public {
        voting.setVotingDelegate(VOTER);
        weights.pop();
        vm.prank(VOTER);
        vm.expectRevert("length mismatch");
        voting.voteGaugeWeight(address(this), gauges, weights);
    }

    function testRotationAndRevocation() public {
        voting.setVotingDelegate(VOTER);
        voting.setVotingDelegate(OTHER);
        _cannotVote(VOTER);
        _canVote(OTHER);
        voting.setVotingDelegate(address(0));
        _cannotVote(OTHER);
        _canVote(address(this));
    }

    function testVotingFollowsAcceptedOwnership() public {
        voting.setVotingDelegate(VOTER);
        booster.setPendingOwner(OTHER);
        _cannotVote(OTHER);
        vm.prank(OTHER);
        booster.acceptPendingOwner();
        _cannotVote(address(this));
        _canVote(OTHER);
        _canVote(VOTER);
        vm.prank(OTHER);
        voting.setVotingDelegate(address(0));
        _cannotVote(VOTER);
    }

    function testDelegateHasNoAdministrativePrivileges() public {
        address fxn = booster.fxn();
        vm.expectRevert("!o_auth");
        vm.prank(OTHER);
        voting.setVotingDelegate(OTHER);
        voting.setVotingDelegate(VOTER);
        vm.startPrank(VOTER);
        vm.expectRevert("!o_auth");
        voting.setVotingDelegate(OTHER);
        vm.expectRevert("!o_auth");
        booster.setPendingOwner(VOTER);
        vm.expectRevert("!o_auth");
        booster.setFeeQueue(VOTER);
        vm.expectRevert("!o_auth");
        booster.recoverERC20FromProxy(fxn, 1, VOTER);
        vm.expectRevert("!o_auth");
        booster.shutdownSystem();
        vm.stopPrank();
        assertEq(voting.votingDelegate(), VOTER);
    }
}
