// SPDX-License-Identifier: MIT
pragma solidity 0.8.10;

import {ReentrancyGuard} from "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import {IBooster} from "../interfaces/IBooster.sol";
import {IFxnGauge} from "../interfaces/IFxnGauge.sol";
import {IGaugeController} from "../interfaces/IGaugeController.sol";
import {IPoolRegistry} from "../interfaces/IPoolRegistry.sol";
import {IProxyVault} from "../interfaces/IProxyVault.sol";
import {IVoterProxy} from "../interfaces/IVoterProxy.sol";
import {StakingProxyBase} from "./StakingProxyBase.sol";

/// @notice Add FX liquidity gauges by controller index. Booster remains the registry's sole operator.
contract PoolManager is ReentrancyGuard {
    address public constant vefxnProxy = 0xd11a4Ee017cA0BECA8FA45fF2abFe9C6267b7881;
    IGaugeController public constant gaugeController = IGaugeController(0xe60eB8098B34eD775ac44B1ddE864e098C6d7f37);

    int128 private constant LIQUIDITY = 0;
    address private constant FXN_MINTER = 0xC8b194925D55d5dE9555AD1db74c149329F71DeF;

    IPoolRegistry public immutable poolRegistry;
    uint256 public indexedPools;
    // Latest indexed PID + 1 per staking address. Zero means unseen; PID 0 is valid.
    mapping(address => uint256) public gaugeMap;
    // External listings can overlap. Link those PIDs to their predecessor (also PID + 1).
    mapping(uint256 => uint256) private previousPool;

    bool public useOpererators = true;
    mapping(address => bool) public operators;
    address public implementation;

    event OperatorSet(address indexed operator, bool allowed);
    event UseOperatorsSet(bool enabled);
    event ImplementationSet(address indexed implementation);
    event PoolAdded(uint256 indexed gaugeIndex, address indexed gauge, uint256 indexed pid, int128 gaugeType);

    constructor(address[] memory initialOperators) {
        for (uint256 i; i < initialOperators.length; ++i) {
            address operator = initialOperators[i];
            require(operator != address(0) && !operators[operator], "invalid operator");
            _setOperator(operator, true);
        }
        IPoolRegistry registry = IPoolRegistry(_booster().poolRegistry());
        poolRegistry = registry;
        indexedPools = _indexPools(registry);
    }

    // Seed at deployment, then catch only rows appended outside this manager (e.g. during handoff).
    function _indexPools(IPoolRegistry registry) internal returns (uint256 count) {
        count = registry.poolLength();
        for (uint256 i = indexedPools; i < count; ++i) {
            (, address gauge,,,) = registry.poolInfo(i);
            uint256 prior = gaugeMap[gauge];
            if (prior != 0) previousPool[i] = prior;
            gaugeMap[gauge] = i + 1;
        }
    }

    function _checkAvailable(address gauge) internal view {
        uint256 entry = gaugeMap[gauge];
        while (entry != 0) {
            uint256 pid = entry - 1;
            (,,,, uint8 active) = poolRegistry.poolInfo(pid);
            require(active == 0, "duplicate gauge");
            entry = previousPool[pid];
        }
    }

    function _booster() internal view returns (IBooster) {
        return IBooster(IVoterProxy(vefxnProxy).operator());
    }

    modifier onlyOwner() {
        require(msg.sender == _booster().owner(), "!owner");
        _;
    }

    function setOperator(address operator, bool allowed) external onlyOwner {
        _setOperator(operator, allowed);
    }

    function _setOperator(address operator, bool allowed) internal {
        operators[operator] = allowed;
        emit OperatorSet(operator, allowed);
    }

    function setUseOperators(bool enabled) external onlyOwner {
        useOpererators = enabled;
        emit UseOperatorsSet(enabled);
    }

    /// @dev Zero disables new listings without modifying existing pools.
    function setImplementation(address candidate) external onlyOwner {
        if (candidate != address(0)) _checkImplementation(_booster(), candidate);
        implementation = candidate;
        emit ImplementationSet(candidate);
    }

    // Recheck against the live Booster at listing, including after a handoff.
    function _checkImplementation(IBooster booster, address candidate) internal view {
        require(candidate.code.length != 0, "invalid implementation");
        StakingProxyBase vault = StakingProxyBase(candidate);
        require(vault.vaultType() == IProxyVault.VaultType.Erc20Basic, "wrong vault type");
        require(vault.vaultVersion() == 2, "wrong vault version");
        require(booster.poolRegistry() == address(poolRegistry), "wrong registry");
        require(vault.poolRegistry() == address(poolRegistry), "wrong registry");
        address fees = booster.feeRegistry();
        require(fees.code.length != 0 && vault.feeRegistry() == fees, "wrong fee registry");
        require(vault.fxnMinter() == FXN_MINTER, "wrong minter");
    }

    function addPool(uint256 gaugeIndex) external nonReentrant returns (uint256 pid) {
        require(!useOpererators || operators[msg.sender], "!operator");
        IBooster booster = _booster();
        require(!booster.isShutdown(), "shutdown");

        int128 count = gaugeController.n_gauges();
        require(count > 0 && gaugeIndex < uint128(count), "invalid index");
        address gauge = gaugeController.gauges(gaugeIndex);
        require(gauge.code.length != 0, "invalid gauge");
        // gauge_types also reverts for addresses not registered with the FX controller.
        int128 gaugeType = gaugeController.gauge_types(gauge);
        require(gaugeType == LIQUIDITY, "unsupported type");
        address template = implementation;
        _checkImplementation(booster, template);

        IFxnGauge staking = IFxnGauge(gauge);
        require(staking.controller() == address(gaugeController), "wrong controller");
        require(staking.isActive(), "inactive");
        require(staking.getStakerVoteOwner(vefxnProxy) == address(0), "cannot share");
        address token = staking.stakingToken();
        require(token.code.length != 0 && token != gauge, "invalid token");

        pid = _indexPools(poolRegistry);
        _checkAvailable(gauge);
        booster.addPool(template, gauge, token);
        // Deactivation is permanent, so a replacement need not retain the old chain.
        gaugeMap[gauge] = pid + 1;
        indexedPools = pid + 1;
        emit PoolAdded(gaugeIndex, gauge, pid, gaugeType);
    }
}
