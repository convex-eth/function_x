// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

interface IBooster {
   function addPool(address _implementation, address _stakingAddress, address _stakingToken) external;
   function deactivatePool(uint256 _pid) external;
   function votingDelegate() external view returns(address);
   function setVotingDelegate(address _voter) external;
   function voteGaugeWeight(address _controller, address[] calldata _gauge, uint256[] calldata _weight) external;
   function setDelegate(address _delegateContract, address _delegate, bytes32 _space) external;
   function owner() external view returns(address);
   function poolRegistry() external view returns(address);
   function feeRegistry() external view returns(address);
   function rewardManager() external returns(address);
   function isShutdown() external view returns(bool);
   function setPoolFees(uint256 _fees) external;
   function claimFees() external;
   function claimBoostFees() external;
   function createVault(uint256 _pid) external returns (address);
}