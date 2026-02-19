// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title VedaUltimateVault
 * @author Priyanshu (MonyMaxx)
 * @notice Enterprise-grade USDe Vault with async withdrawal and 2-step governance.
 * @dev Implements strict 72-hour delay buffer and emergency controls.
 */
contract VedaUltimateVault is ReentrancyGuard {
    
    // --- Constants & Immutables (Gas Optimized) ---
    // FIXED: Corrected Checksum Address for USDe
    address public constant USDe = 0x4c9eDd5852CD333f082Fa19C6703B8d073932752;
    address public immutable externalAuthority; // Cannot be changed, maximum security
    uint256 public constant WITHDRAW_DELAY = 3 days;

    // --- State Variables ---
    address public manager;
    address public pendingManager; // For 2-step transfer safety
    bool public isPaused;

    struct WithdrawalRequest {
        uint128 amount;
        uint64 timestamp;
    }

    mapping(address => WithdrawalRequest) public withdrawalRequests;

    // --- Events (For Off-chain Tracking) ---
    event WithdrawalRequested(address indexed user, uint256 amount, uint256 unlockTime);
    event WithdrawalClaimed(address indexed user, uint256 amount);
    event WithdrawalCancelled(address indexed user);
    event ManagerTransferStarted(address indexed currentManager, address indexed newManager);
    event ManagerTransferCompleted(address indexed newManager);
    event EmergencyPause(bool status);

    // --- Custom Errors (Gas Efficient) ---
    error Unauthorized();
    error VaultPaused();
    error RequestPending(); // Cannot request twice
    error NoRequestFound();
    error TimelockActive(uint256 timeLeft);
    error TransferFailed();

    // --- Modifiers ---
    modifier onlyAuthority() {
        if (msg.sender != externalAuthority) revert Unauthorized();
        _;
    }

    modifier onlyManager() {
        if (msg.sender != manager) revert Unauthorized();
        _;
    }

    constructor(address _authority, address _manager) {
        externalAuthority = _authority;
        manager = _manager;
    }

    // --- 🛡️ Governance: 2-Step Manager Transfer ---
    
    /// @notice Starts the handover to a new manager (Safety Step 1)
    function setPendingManager(address _newManager) external onlyAuthority {
        pendingManager = _newManager;
        emit ManagerTransferStarted(manager, _newManager);
    }

    /// @notice New manager accepts the role (Safety Step 2)
    function acceptManagerRole() external {
        if (msg.sender != pendingManager) revert Unauthorized();
        manager = pendingManager;
        pendingManager = address(0);
        emit ManagerTransferCompleted(manager);
    }

    /// @notice Emergency stop for the vault
    function setPause(bool _status) external onlyAuthority {
        isPaused = _status;
        emit EmergencyPause(_status);
    }

    // --- 🏦 Core User Logic ---

    /// @notice Step 1: Request a withdrawal (Starts 3-day timer)
    function requestWithdraw(uint128 _amount) external nonReentrant {
        if (isPaused) revert VaultPaused();
        if (withdrawalRequests[msg.sender].amount > 0) revert RequestPending(); // Finish one request first

        // Pull tokens from user to vault (User must approve first)
        bool success = IERC20(USDe).transferFrom(msg.sender, address(this), _amount);
        if (!success) revert TransferFailed();

        withdrawalRequests[msg.sender] = WithdrawalRequest({
            amount: _amount,
            timestamp: uint64(block.timestamp)
        });

        emit WithdrawalRequested(msg.sender, _amount, block.timestamp + WITHDRAW_DELAY);
    }

    /// @notice Step 2: Claim funds after timer ends
    function claimWithdraw() external nonReentrant {
        WithdrawalRequest memory req = withdrawalRequests[msg.sender];
        
        if (req.amount == 0) revert NoRequestFound();
        if (block.timestamp < req.timestamp + WITHDRAW_DELAY) {
            revert TimelockActive((req.timestamp + WITHDRAW_DELAY) - block.timestamp);
        }

        delete withdrawalRequests[msg.sender]; // Gas refund & re-entrancy protection

        bool success = IERC20(USDe).transfer(msg.sender, req.amount);
        if (!success) revert TransferFailed();

        emit WithdrawalClaimed(msg.sender, req.amount);
    }

    /// @notice Optional: User can cancel request and get tokens back immediately (if they change mind)
    function cancelRequest() external nonReentrant {
        WithdrawalRequest memory req = withdrawalRequests[msg.sender];
        if (req.amount == 0) revert NoRequestFound();

        delete withdrawalRequests[msg.sender];

        bool success = IERC20(USDe).transfer(msg.sender, req.amount);
        if (!success) revert TransferFailed();

        emit WithdrawalCancelled(msg.sender);
    }
}