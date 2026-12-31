// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Booster} from "../src/Booster.sol";
import {FxnVoterProxy} from "../src/FxnVoterProxy.sol";
import {IDelegation} from "../src/interfaces/IDelegation.sol";
import {FeeDepositV2} from "../src/FeeDepositV2.sol";
import {FeeReceiverCvxFxn} from "../src/FeeReceiverCvxFxn.sol";

interface IFeeClaimFor {
    function claim(address account) external returns (uint256);
}

interface IGaugeVotes {
    function vote_user_slopes(address voter, address gauge) external view returns (uint256, uint256, uint256);
}

contract BoosterForkTest is Test {
    FxnVoterProxy constant PROXY = FxnVoterProxy(0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881);

    function _fork() internal returns (Booster) {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0);
        // A week with an unclaimed distribution for the existing veFXN position.
        vm.createSelectFork(rpc, 26_697_000);
        return Booster(PROXY.operator());
    }

    function _replaceBooster(Booster old) internal returns (Booster next) {
        next = new Booster(address(PROXY), old.fxnDepositor(), old.cvxfxn(), old.poolRegistry(), old.feeRegistry());
        next.setFeeToken(old.feeToken(), old.feeDistro());
        next.setFeeQueue(old.feeQueue());
        vm.prank(old.owner());
        old.shutdownSystem();
        vm.prank(PROXY.owner());
        PROXY.setOperator(address(next));
    }

    function testPermissionlessClaimReachesLiveFeeRecipients() public {
        Booster old = _fork();
        IERC20 token = IERC20(old.feeToken());
        FeeDepositV2 queue = FeeDepositV2(old.feeQueue());
        address platform = queue.platformReceiver();
        address staking = FeeReceiverCvxFxn(queue.cvxfxnReceiver()).rewardAddress();

        IFeeClaimFor distributor = IFeeClaimFor(old.feeDistro());
        vm.prank(address(0xCAFE));
        uint256 claimed = distributor.claim(address(PROXY));
        assertGt(claimed, 0);
        assertEq(token.balanceOf(address(PROXY)), claimed);

        // The deployed Booster only forwards the delta from its own claim.
        old.claimFees();
        assertEq(token.balanceOf(address(PROXY)), claimed);

        Booster next = _replaceBooster(old);

        uint256 beforePlatform = token.balanceOf(platform);
        uint256 beforeStaking = token.balanceOf(staking);
        assertEq(token.balanceOf(address(queue)), 0);
        assertEq(queue.vlcvxIncentive(), 0);
        uint256 platformFee = claimed * queue.platformIncentive() / queue.denominator();
        vm.prank(address(0xBEEF));
        next.claimFees();
        assertEq(token.balanceOf(address(PROXY)), 0);
        assertEq(token.balanceOf(address(queue)), 0);
        assertEq(token.balanceOf(platform) - beforePlatform, platformFee);
        assertEq(token.balanceOf(staking) - beforeStaking, claimed - platformFee);
    }

    function testVotingDelegateUpdatesProxyGaugeAndSnapshot() public {
        Booster next = _replaceBooster(_fork());
        address voter = address(0xBEEF);
        next.setVotingDelegate(voter);
        IDelegation registry = IDelegation(0x469788fE6E9E9681C6ebF3bF78e7Fd26Fc015446);
        bytes32 space = "fxn.eth";
        assertNotEq(registry.delegation(address(PROXY), space), voter);
        vm.prank(voter);
        next.setDelegate(address(registry), voter, space);
        assertEq(registry.delegation(address(PROXY), space), voter);

        // Respect the controller's cooldown, then reduce an existing vote by one basis point.
        vm.warp(block.timestamp + 11 days);
        IGaugeVotes controller = IGaugeVotes(0xe60eB8098B34eD775ac44B1ddE864e098C6d7f37);
        address[] memory gauges = new address[](1);
        gauges[0] = 0xA5250C540914E012E22e623275E290c4dC993D11;
        uint256[] memory weights = new uint256[](1);
        (, uint256 prev,) = controller.vote_user_slopes(address(PROXY), gauges[0]);
        assertGt(prev, 0);
        weights[0] = prev - 1;
        vm.prank(voter);
        next.voteGaugeWeight(address(controller), gauges, weights);
        (, uint256 power,) = controller.vote_user_slopes(address(PROXY), gauges[0]);
        assertEq(power, weights[0]);
    }
}
